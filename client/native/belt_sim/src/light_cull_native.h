#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native hot-path culling, sorting, MultiMesh buffer packing, and shadow frustum math
// for lamp_lights.gd, signal_lights.gd, working_glow.gd, and sun_shadows.gd.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/plane.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <vector>

namespace godot {

class LightCullNative : public RefCounted {
	GDCLASS(LightCullNative, RefCounted)

	// Shared cull/sort outputs
	PackedInt32Array order_;
	PackedFloat32Array d2_;
	PackedInt32Array buckets_;

	// Shared MultiMesh & OmniLight pool outputs
	PackedFloat32Array bulb_buf_;
	AABB bulb_aabb_;
	PackedVector3Array spots_;
	PackedColorArray tints_;
	PackedFloat32Array real_weights_;

	PackedByteArray light_visible_;
	PackedVector3Array light_pos_;
	PackedColorArray light_col_;
	PackedFloat32Array light_energy_;
	PackedFloat32Array light_range_;

	// Machines' lamps waiting for cull_and_pack_signals, and their places in its palette
	std::vector<Vector3> machine_pos_;
	std::vector<int32_t> machine_color_;

	// Lamp lightmap splat outputs
	PackedVector2Array lamp_splat_pos_;
	PackedColorArray lamp_splat_col_;
	PackedFloat32Array lamp_splat_rng_;
	PackedVector2Array kept_cpx_;
	PackedFloat32Array kept_rpx_;
	PackedColorArray kept_custom_;

	// WorkingGlow outputs
	PackedInt32Array wg_alive_indices_;
	PackedFloat32Array wg_alive_levels_;
	std::vector<PackedFloat32Array> wg_sheet_bufs_;
	PackedInt32Array wg_sheet_counts_;
	PackedInt32Array wg_sheet_caps_;
	PackedVector2Array wg_far_pos_;
	PackedColorArray wg_far_col_;
	PackedFloat32Array wg_far_energy_;

public:
	// Frustum & color helpers
	PackedFloat32Array build_frustum(const TypedArray<Plane> &p_planes, const Vector3 &p_ahead) const;
	bool point_in_frustum(const PackedFloat32Array &p_frustum, const Vector3 &p_pt, double p_margin) const;
	double smooth_fade(double p_lo, double p_hi, double p_d) const;
	Color glow_tint(const Color &p_c, const Color &p_glow_color) const;

	// LampLights
	int cull_lamps(const PackedVector2Array &p_pos, const Vector2 &p_focus, double p_detail_dist,
			double p_near2, double p_margin, double p_light_height, int p_max_bulbs,
			bool p_use_frustum, const PackedFloat32Array &p_frustum);
	int pack_lamps(const PackedVector2Array &p_pos, const PackedColorArray &p_colors,
			const PackedByteArray &p_flags, const PackedFloat32Array &p_heights,
			const PackedFloat64Array &p_params);
	int pack_lightmap_splats(const PackedVector2Array &p_extra_pos, const PackedColorArray &p_extra_col,
			const PackedFloat32Array &p_extra_energy, const PackedFloat32Array &p_extra_rng,
			const Vector2 &p_origin, double p_step, int p_map_size, double p_lightmap_gain);

	// SignalLights
	// Machines' status lamps for the next cull_and_pack_signals, which takes them with its own lights and forgets
	// them; how many there are so far. A machine's state (unit -> `mst` value) picks its colour, a place in the
	// palette or -1 for none, out of the `p_codes` its row starts in p_table. A machine not in p_states has no lamp.
	int add_machine_lamps(const PackedInt64Array &p_units, const PackedVector3Array &p_spots, const PackedInt32Array &p_rows,
			const PackedInt32Array &p_table, int p_codes, const Dictionary &p_states);
	int cull_and_pack_signals(const PackedVector3Array &p_pos, const PackedInt32Array &p_state,
			const PackedColorArray &p_state_colors_lin, const PackedColorArray &p_state_colors_srgb,
			const PackedFloat64Array &p_params, const PackedFloat32Array &p_frustum);

	// WorkingGlow
	int step_working_glow(const PackedByteArray &p_on, const PackedByteArray &p_hidden,
			const PackedInt32Array &p_dirs, const PackedVector2Array &p_pos,
			const PackedVector3Array &p_offsets, const PackedInt32Array &p_sheet_idx,
			const PackedFloat32Array &p_card_w, const PackedColorArray &p_col,
			const PackedFloat32Array &p_base_energy, const PackedFloat32Array &p_flicker,
			const PackedFloat32Array &p_seeds, const PackedFloat32Array &p_levels,
			const PackedFloat32Array &p_ground_h, const PackedFloat32Array &p_sheet_aspect,
			const PackedInt32Array &p_sheet_frames, const PackedFloat32Array &p_sheet_fps,
			const PackedInt32Array &p_sheet_mm_caps, const PackedFloat64Array &p_params,
			const PackedFloat32Array &p_frustum);

	// LookLuts: Factorio's colour tables (light_look_lut.cpp)
	Vector3 look_lut_ratio(const PackedByteArray &p_day, const PackedByteArray &p_table, const PackedFloat64Array &p_film) const;
	PackedByteArray look_lut_build(const PackedByteArray &p_day, const PackedByteArray &p_a, const PackedByteArray &p_b,
			double p_t, const Vector3 &p_gain, double p_saturation, double p_contrast, int p_size, const PackedFloat64Array &p_film) const;
	Vector3 look_lut_gain(const Vector3 &p_ratio) const;
	PackedFloat32Array pack_lamp_ground(const PackedVector2Array &p_pos, const PackedColorArray &p_colors,
			const PackedByteArray &p_flags, double p_intensity, double p_dim_intensity, double p_radius,
			const PackedVector2Array &p_extra_pos, const PackedColorArray &p_extra_col, const PackedFloat32Array &p_extra_energy,
			const PackedFloat32Array &p_extra_rng, const Vector3 &p_left, double p_noon, const Vector2 &p_origin, double p_step,
			int p_map_size) const;

	// SunShadows math
	Vector2 shadow_ground_depths(const PackedVector3Array &p_origins, const PackedVector3Array &p_rays,
			const Vector3 &p_cam_pos, const Vector3 &p_forward, double p_cam_near,
			double p_ground_y, double p_below) const;
	double shadow_texels_per_tile(const Vector3 &p_cam_pos, const Basis &p_cam_basis, bool p_is_ortho,
			double p_fov, double p_cam_size, double p_near, double p_far, double p_aspect,
			double p_shadow_dist, int p_shadow_mode, double p_split1, double p_split3,
			int p_atlas_size, bool p_last) const;
	double shadow_distance_for(double p_furthest, double p_cap, double p_current, double p_fade,
			bool p_old_fit) const;
	bool shadow_reaches_far(const Vector2 &p_depths, double p_distance, bool p_now) const;
	Vector3 shadow_split_fractions(const Vector2 &p_depths, double p_distance, int p_splits, double p_at) const;
	Vector3 shadow_ortho_split_ends(const Vector2 &p_depths, double p_reach, double p_near, int p_splits) const;
	Vector3 shadow_ortho_fractions(const Vector3 &p_ends, double p_near, double p_far) const;
	double shadow_blur_for(double p_edge_tiles, double p_texels_a_tile, int p_filter) const;

	// Getters
	PackedInt32Array get_order() const { return order_; }
	PackedFloat32Array get_d2() const { return d2_; }
	PackedInt32Array get_buckets() const { return buckets_; }

	PackedFloat32Array get_bulb_buf() const { return bulb_buf_; }
	AABB get_bulb_aabb() const { return bulb_aabb_; }
	PackedVector3Array get_spots() const { return spots_; }
	PackedColorArray get_tints() const { return tints_; }
	PackedFloat32Array get_real_weights() const { return real_weights_; }

	PackedByteArray get_light_visible() const { return light_visible_; }
	PackedVector3Array get_light_pos() const { return light_pos_; }
	PackedColorArray get_light_col() const { return light_col_; }
	PackedFloat32Array get_light_energy() const { return light_energy_; }
	PackedFloat32Array get_light_range() const { return light_range_; }

	PackedVector2Array get_kept_cpx() const { return kept_cpx_; }
	PackedFloat32Array get_kept_rpx() const { return kept_rpx_; }
	PackedColorArray get_kept_custom() const { return kept_custom_; }

	PackedInt32Array get_wg_alive_indices() const { return wg_alive_indices_; }
	PackedFloat32Array get_wg_alive_levels() const { return wg_alive_levels_; }
	PackedFloat32Array get_wg_sheet_buf(int p_sheet) const;
	int get_wg_sheet_count(int p_sheet) const;
	int get_wg_sheet_cap(int p_sheet) const;
	PackedVector2Array get_wg_far_pos() const { return wg_far_pos_; }
	PackedColorArray get_wg_far_col() const { return wg_far_col_; }
	PackedFloat32Array get_wg_far_energy() const { return wg_far_energy_; }

protected:
	static void _bind_methods();
};

} // namespace godot
