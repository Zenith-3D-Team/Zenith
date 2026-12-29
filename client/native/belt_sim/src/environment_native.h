#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native hot-path math, grid propagation, particle steppers, kinematics, and MultiMesh buffer
// packing for fluids_power.gd, pollution.gd, rockets.gd, rocket_vfx.gd, ghosts.gd, and remote_fog.gd.

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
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
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

class EnvironmentNative : public RefCounted {
	GDCLASS(EnvironmentNative, RefCounted)

	// Pollution grid state
	struct PolEntry {
		float raw = 0.0f;
		float tx = 0.0f;
		float ty = 0.0f;
		float sx = 0.0f;
		float sy = 0.0f;
		bool has_target = false;
		bool has_shown = false;
	};
	std::unordered_map<int64_t, PolEntry> pol_map_;
	std::vector<float> pol_local_grid_;
	std::vector<float> pol_blur_tmp_;
	PackedInt32Array pol_smog_chunks_;
	Rect2i pol_smog_bounds_;

	// RocketVfx pools
	struct SmokePuff {
		Vector3 pos;
		Vector3 vel;
		float age = 0.0f;
		float life = 1.0f;
		float size0 = 1.0f;
		float size1 = 4.0f;
		Color color;
		float heat = 0.0f;
		float seed = 0.0f;
		float spin = 0.0f;
		float spin_rate = 0.0f;
		float drag = 0.0f;
		float rise = 0.0f;
	};
	struct Spark {
		Vector3 pos;
		Vector3 vel;
		float age = 0.0f;
		float life = 1.0f;
		Color color;
		float width = 0.14f;
		float drag = 0.7f;
	};
	std::vector<SmokePuff> rvfx_smoke_;
	int rvfx_smoke_cursor_ = 0;
	PackedFloat32Array rvfx_smoke_buf_;

	std::vector<Spark> rvfx_sparks_;
	int rvfx_spark_cursor_ = 0;
	PackedFloat32Array rvfx_spark_buf_;

	PackedFloat32Array rvfx_beacon_buf_;

	// Member StringName keys (avoid function-local static StringName teardown issues)
	StringName sn_amount_;
	StringName sn_capacity_;
	StringName sn_fluid_;
	StringName sn_cy_;
	StringName sn_r_;
	StringName sn_half_len_;
	StringName sn_rgba_;
	StringName sn_far_cur_;
	StringName sn_far_changed_;
	StringName sn_smog_changed_;
	StringName sn_smog_chunks_;
	StringName sn_smog_bounds_;
	StringName sn_raw_;
	StringName sn_dying_;
	StringName sn_smog_;
	StringName sn_aloft_;
	StringName sn_drawn_;
	StringName sn_hide_flags_;

	// FluidsPower: a tank window's level on its way from one reading to the next (fp_pack_tank_windows).
	struct TankLevel {
		float from = 0.0f;
		float to = 0.0f;
		float start = 0.0f; // on the shader's clock `odd` (f3d_anim_time: x even, y odd epochs)
		bool odd = false;
		bool known = false; // read at least once
		Color col;
	};
	std::unordered_map<int64_t, TankLevel> tank_levels_;

	void _init_keys();

public:
	EnvironmentNative();

	// FluidsPower
	Array fp_build_pipe_fluid_mesh() const;
	Dictionary fp_compute_pipe_cavity(const Array &p_glass_verts, bool p_horizontal, const AABB &p_aabb) const;
	PackedFloat32Array fp_pack_no_power_icons(const PackedVector2Array &p_pos, const PackedFloat32Array &p_tops,
			double p_icon_size) const;
	Array fp_build_tank_window_mesh(double p_frame, double p_proud, double p_behind) const;
	PackedFloat32Array fp_measure_tank_wall(const Array &p_surfaces, const Basis &p_turn) const;
	Array fp_pack_tank_windows(const PackedInt64Array &p_units, const PackedVector2Array &p_pos,
			const PackedFloat32Array &p_shapes, const PackedFloat32Array &p_fills,
			const PackedColorArray &p_cols, const Vector2 &p_clock, double p_glide);
	bool fp_fl_windows_changed(const PackedInt32Array &p_units, const Dictionary &p_before,
			const Dictionary &p_after) const;

	// Pollution
	Vector2 pol_levels(double p_p, double p_damage) const;
	void pol_clear();
	int pol_target_count() const;
	int pol_shown_count() const;
	bool pol_has_target(const Vector2i &p_c) const;
	int pol_handle(int p_cx, int p_cy, int p_w, const Array &p_values, double p_damage,
			bool p_cache_enabled, const Rect2i &p_live_rect, const Vector2i &p_focus_chunk,
			int p_live_clear_radius);
	int pol_handle_sparse(const Array &p_values, double p_damage, const Rect2i &p_live_rect);
	int pol_set_chunk(const Vector2i &p_c, double p_amount, double p_damage, bool p_check_live,
			const Rect2i &p_live_rect);
	int pol_update_damage(double p_new_damage);
	void pol_trim_cache(const Vector2i &p_focus_chunk, int p_max_chunks);
	bool pol_ease(double p_delta, double p_ease_sec);
	Dictionary pol_write_grid(const Vector2i &p_origin, const Vector2i &p_far_origin, int p_size,
			int p_far_size, int p_far_cell, int p_aloft_radius, double p_smog_shown,
			bool p_want_smog, const PackedByteArray &p_far_prev);
	bool pol_smog_in_view(const Rect2i &p_rect) const;
	Variant pol_view_chunks(const PackedVector3Array &p_origins, const PackedVector3Array &p_rays,
			double p_low, int p_pad) const;
	Dictionary pol_sample_at(const Vector2 &p_point) const;
	PackedByteArray pol_serialize_raw(double p_damage) const;
	double pol_deserialize_raw(const PackedByteArray &p_buf, double p_fallback_damage);
	Dictionary pol_export_raw() const;
	void pol_import_raw(const Dictionary &p_raw, double p_damage);
	PackedInt32Array get_pol_smog_chunks() const { return pol_smog_chunks_; }
	Rect2i get_pol_smog_bounds() const { return pol_smog_bounds_; }

	// Rockets
	double rkt_ignition_at(double p_t, double p_ignite_after, double p_engine_start) const;
	double rkt_climb_at(double p_t, double p_climb_scale, double p_climb_power) const;
	PackedFloat64Array rkt_step_launch(double p_t, double p_delta, bool p_driven, double p_driven_h,
			double p_driven_ign, const PackedFloat64Array &p_params) const;
	PackedFloat64Array rkt_step_silo(int p_phase, int p_prev_phase, double p_since, double p_keep,
			double p_glow, double p_ember, double p_shock, double p_lift, double p_clamps,
			double p_work_glow, double p_rise_p, bool p_launching, double p_delta,
			const PackedFloat64Array &p_params) const;
	PackedFloat32Array rkt_pack_asteroid_chunks(const PackedVector2Array &p_pos, const PackedVector2Array &p_vel,
			const PackedVector2Array &p_off, const PackedFloat32Array &p_phase, const PackedByteArray &p_held,
			double p_dt, double p_t, double p_scale, double p_height, double p_settle, int p_mm_cap) const;

	// Passing asteroids (passing_asteroids.gd)
	Array rkt_pack_passing(const PackedVector3Array &p_pos, const PackedFloat32Array &p_size,
			const PackedFloat32Array &p_phase, const PackedInt32Array &p_slot, const PackedInt32Array &p_caps,
			const PackedFloat64Array &p_params, const Vector3 &p_camera) const;
	Rect2i rkt_deck_rect(const PackedInt32Array &p_ids, const PackedByteArray &p_kinds, int p_size) const;

	// RocketVfx
	void rvfx_reset();
	int rvfx_smoke_count() const { return (int)rvfx_smoke_.size(); }
	int rvfx_spark_count() const { return (int)rvfx_sparks_.size(); }
	void rvfx_emit_smoke(const Vector3 &p_pos, const Vector3 &p_vel, double p_size0, double p_size1,
			double p_life, const Color &p_color, double p_heat, double p_drag, double p_rise,
			double p_spin_rate, double p_seed, double p_spin, double p_spin_vel, int p_capacity);
	void rvfx_emit_spark(const Vector3 &p_pos, const Vector3 &p_vel, double p_life, const Color &p_color,
			double p_width, double p_drag, int p_capacity);
	int rvfx_step_smoke(double p_delta, int p_capacity);
	int rvfx_step_sparks(double p_delta, int p_capacity);
	int rvfx_pack_beacons(const PackedVector3Array &p_pos, const PackedColorArray &p_col,
			const PackedFloat32Array &p_gh, int p_capacity);
	PackedFloat32Array get_rvfx_smoke_buf() const { return rvfx_smoke_buf_; }
	PackedFloat32Array get_rvfx_spark_buf() const { return rvfx_spark_buf_; }
	PackedFloat32Array get_rvfx_beacon_buf() const { return rvfx_beacon_buf_; }
	PackedFloat64Array rvfx_plume_params(double p_throttle, double p_climbed, double p_flicker) const;
	PackedFloat64Array rvfx_silo_kinematics(double p_lift, double p_clamps, double p_work_glow,
			double p_gh, double p_shaft_depth, const PackedFloat64Array &p_rig = PackedFloat64Array()) const;
	Array rvfx_build_shaft_mesh(double p_shaft_depth) const;
	Array rvfx_build_elevator_mesh() const;
	Array rvfx_build_clamp_arm_mesh() const;
	Array rvfx_build_plume_mesh(double p_top_r, double p_bottom_r) const;
	Array rvfx_build_ring_mesh() const;

	// Ghosts
	Array ghost_skin_surface(const PackedVector3Array &p_verts, const PackedVector3Array &p_norms,
			const PackedFloat32Array &p_tangs, const PackedFloat32Array &p_skin,
			const Ref<Image> &p_image) const;
	PackedFloat32Array ghost_pack_xforms(const TypedArray<Transform3D> &p_xforms) const;
	int ghost_pipe_mask(const Vector2 &p_pos, bool p_is_heat, const PackedInt32Array &p_map_pos,
			const PackedInt32Array &p_map_kind, const PackedInt32Array &p_map_dir) const;

	// RemoteFog
	bool fog_chunk_seen(const Vector2i &p_chunk, const Vector2 &p_char_pos, double p_char_rad,
			const PackedInt32Array &p_radars, bool p_robo_ok) const;
	PackedByteArray fog_build_mask_from_chunks(const PackedInt32Array &p_chunks,
			const PackedByteArray &p_has_ground, const PackedByteArray &p_robo_ok,
			const Vector2i &p_origin, int p_size, const Vector2 &p_char_pos, double p_char_rad,
			const PackedInt32Array &p_radars) const;
	PackedByteArray fog_build_mask_fallback(const Vector2i &p_origin, int p_size, const Vector2 &p_char_pos,
			double p_char_rad, const PackedInt32Array &p_radars,
			const PackedInt32Array &p_robo_chunks) const;
	Dictionary fog_eval_chunks(const PackedInt32Array &p_chunks, const PackedByteArray &p_has_ground,
			const PackedByteArray &p_robo_near, const Vector2 &p_char_pos, double p_char_rad,
			const PackedInt32Array &p_radars) const;

protected:
	static void _bind_methods();
};

} // namespace godot
