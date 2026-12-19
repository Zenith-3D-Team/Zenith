#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// WeaponFxNative: C++17 hot-loop acceleration for weapon_fx.gd and vehicle_tracks.gd.
// Owns:
// - Flyer kinematics, frustum/distance trail culling, and direct SpriteFxNative card updates
// - Stream particle physics and expiry via SpriteFxNative
// - Beam segment card updates via SpriteFxNative
// - Bullet tracer ring buffer and 16-float MultiMesh buffer packing + RenderingServer upload
// - Explosion spatial dedup hash
// - Combat light want scoring, fire/stream spatial cell merging, and top-K selection
// - Vehicle tracks & ballistic dirt ring-buffer kinematics + 20-float MultiMesh buffer packing

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/rid.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace godot {

class WeaponFxNative : public RefCounted {
	GDCLASS(WeaponFxNative, RefCounted)

public:
	static constexpr int MAX_TRACERS = 96;
	static constexpr int TRACER_STRIDE = 16;
	static constexpr int MAX_TRACKS = 768;
	static constexpr int MAX_DIRT = 800;
	static constexpr int TRACK_STRIDE = 20;

private:
	// --- Spatial dedup ---
	struct DedupEntry {
		uint32_t name_id = 0;
		float x = 0.0f;
		float z = 0.0f;
		int64_t msec = 0;
		int32_t cx = 0;
		int32_t cy = 0;
		bool alive = true;
	};
	std::unordered_map<std::string, uint32_t> dedup_names_;
	std::vector<DedupEntry> dedup_entries_;
	size_t dedup_head_ = 0;
	std::unordered_map<int64_t, std::vector<size_t>> dedup_cells_;
	int dedup_active_ = 0;

	// --- Tracers ---
	struct Tracer {
		float ax = 0.0f, ay = 0.0f, az = 0.0f;
		float bx = 0.0f, by = 0.0f, bz = 0.0f;
		float age = 0.0f;
		float r = 1.0f, g = 1.0f, b = 1.0f;
	};
	std::vector<Tracer> tracers_;
	int tracer_cursor_ = 0;
	PackedFloat32Array tracer_buf_;

	// --- Flyers ---
	struct FlyerCard {
		int32_t pool_id = -1;
		int64_t handle = -1;
	};
	struct FlyerSmk {
		float rate = 0.0f;
		float due = 0.0f;
	};
	struct FlyerSlot {
		int32_t user_id = 0;
		int32_t kind = 0;
		float px = 0.0f, pz = 0.0f;
		float vx = 0.0f, vz = 0.0f;
		float first_x = 0.0f, first_z = 0.0f;
		int64_t at_msec = 0;
		bool near_shooter = false;
		float landing = 0.0f;
		int32_t shadow_pool = -1;
		int64_t shadow_handle = -1;
		std::vector<FlyerCard> cards;
		std::vector<FlyerSmk> smk;
		uint32_t gen = 1;
		int32_t active_pos = -1;
	};
	std::vector<FlyerSlot> flyer_slots_;
	std::vector<int32_t> flyer_active_;
	std::vector<int32_t> flyer_free_;
	PackedInt32Array flyer_smoke_ids_;
	PackedFloat32Array flyer_smoke_vecs_;

	// --- Streams ---
	struct StreamParticle {
		int32_t pool_id = -1;
		int64_t handle = -1;
		float age = 0.0f;
		float dur = 1.0f;
		float ax = 0.0f, ay = 0.0f, az = 0.0f;
		float bx = 0.0f, by = 0.0f, bz = 0.0f;
		float arc_top = 0.0f;
	};
	struct StreamSlot {
		float ss = 1.0f;
		float sa = 1.0f;
		float width = 1.0f;
		float r = 1.0f, g = 1.0f, b = 1.0f, alpha = 1.0f;
		std::vector<StreamParticle> particles;
		uint32_t gen = 1;
		int32_t active_pos = -1;
	};
	std::vector<StreamSlot> stream_slots_;
	std::vector<int32_t> stream_active_;
	std::vector<int32_t> stream_free_;

	// --- Combat Lights ---
	struct LightWant {
		float x = 0.0f, y = 0.0f, z = 0.0f;
		float r = 1.0f, g = 1.0f, b = 1.0f;
		float energy = 0.0f;
		float range = 0.0f;
		float score = 0.0f;
	};
	std::vector<LightWant> light_wants_;
	std::unordered_map<int64_t, std::vector<int32_t>> stream_light_cells_;
	std::unordered_map<int64_t, int32_t> fire_light_cells_;
	PackedFloat32Array lights_out_;

	// --- Vehicle Tracks ---
	struct TrackVehicle {
		float last_x = 0.0f, last_y = 0.0f;
		float last_yaw = 0.0f;
		float left_dist = 0.0f;
		float right_dist = 0.0f;
		float dirt_dist = 0.0f;
		double last_seen = 0.0;
		bool initialized = false;
	};
	std::unordered_map<int64_t, TrackVehicle> track_vehicles_;
	PackedFloat32Array track_buf_;
	PackedFloat32Array dirt_buf_;
	int track_cursor_ = 0;
	int track_used_ = 0;
	double track_active_until_ = 0.0;
	int dirt_cursor_ = 0;
	int dirt_used_ = 0;
	double dirt_active_until_ = 0.0;
	double track_elapsed_ = 0.0;
	double track_clock_ = 0.0;
	double track_prune_timer_ = 0.0;
	uint32_t rng_state_ = 0x9E3779B9u;
	PackedInt64Array pruned_units_;

	uint32_t intern_dedup_name(const String &p_name);
	FlyerSlot *resolve_flyer(int64_t p_handle);
	StreamSlot *resolve_stream(int64_t p_handle);
	const StreamSlot *resolve_stream_const(int64_t p_handle) const;
	inline float randf_unit();
	inline float randf_range(float lo, float hi);
	void emit_track_stamp(float px, float py, float yaw, float side_x, float local_z,
			float width, float length_tiles, float life, bool is_tank, const Color &col);
	void emit_dirt_stamp(const Vector3 &world_pos, const Vector3 &vel, float size,
			float life, int kind, const Color &col);
	void emit_tank_dirt(const Vector3 &base, const Basis &rot, float left_kick_z, float right_kick_z,
			float spd_f, float wet, const Color &clod_color, const Color &dust_color);
	void emit_car_dirt(const Vector3 &base, const Basis &rot, float kick_z,
			float spd_f, float wet, const Color &clod_color, const Color &dust_color);

protected:
	static void _bind_methods();

public:
	WeaponFxNative();

	// Spatial dedup
	void dedup_record(const String &p_name, float p_x, float p_z, int64_t p_now_msec, float p_range);
	bool dedup_has(const String &p_name, float p_x, float p_z, int64_t p_cutoff_msec, float p_range);
	int dedup_prune(int64_t p_cutoff_msec);
	void dedup_clear();
	int dedup_size() const { return dedup_active_; }

	// Tracers
	void tracer_add(const Vector3 &p_a, const Vector3 &p_b, const Color &p_col, bool p_fx_opt);
	int tracer_step(float p_delta, const Vector3 &p_cam_pos, bool p_has_cam, const RID &p_mm_rid);
	void tracer_clear();
	int tracer_count() const { return static_cast<int>(tracers_.size()); }
	PackedFloat32Array tracer_buffer() const { return tracer_buf_; }

	// Flyers
	int64_t flyer_add(int p_user_id, int p_kind, float p_px, float p_pz, float p_first_x, float p_first_z,
			int64_t p_at_msec, bool p_near_shooter, float p_landing,
			const PackedInt32Array &p_card_pools, const PackedInt64Array &p_card_handles,
			int p_shadow_pool, int64_t p_shadow_handle, const PackedFloat32Array &p_smk_rates);
	void flyer_update(int64_t p_handle, float p_px, float p_pz, float p_vx, float p_vz, int64_t p_at_msec);
	void flyer_remove(int64_t p_handle);
	void flyer_clear();
	int step_flyers(float p_delta, int64_t p_now_msec, bool p_has_cam,
			const Vector3 &p_cam_pos, const Vector3 &p_cam_bx, const Vector3 &p_cam_by,
			const PackedFloat32Array &p_cam_planes_abcd, float p_lift_margin,
			bool p_has_avatar, const Vector3 &p_avatar_pos, bool p_fx_opt, Object *p_sprite_fx_nat);
	PackedInt32Array get_flyer_smoke_ids() const { return flyer_smoke_ids_; }
	PackedFloat32Array get_flyer_smoke_vecs() const { return flyer_smoke_vecs_; }

	// Streams
	int64_t stream_add(float p_ss, float p_sa, float p_width, const Color &p_tint);
	void stream_set_style(int64_t p_handle, float p_ss, float p_sa, float p_width, const Color &p_tint);
	void stream_add_particle(int64_t p_handle, int p_pool_id, int64_t p_card_handle, float p_dur,
			const Vector3 &p_from, const Vector3 &p_to, float p_arc_top);
	void stream_remove(int64_t p_handle, Object *p_sprite_fx_nat);
	int stream_particle_count(int64_t p_handle) const;
	void stream_clear(Object *p_sprite_fx_nat);
	void step_streams(float p_delta, Object *p_sprite_fx_nat);

	// Beams
	void beam_step_body(const Vector3 &p_from, const Vector3 &p_to,
			const Vector3 &p_cam_bx, const Vector3 &p_cam_by, const Vector3 &p_cam_bz, bool p_has_cam,
			int p_seg_n, float p_seg_w, float p_angle,
			const PackedInt32Array &p_pools, const PackedInt64Array &p_handles, Object *p_sprite_fx_nat);

	// Combat Lights
	void lights_clear();
	void lights_push(float p_x, float p_y, float p_z, float p_r, float p_g, float p_b, float p_energy, float p_range);
	bool lights_merge_stream(float p_mid_x, float p_mid_y, float p_mid_z, float p_mid_e, float p_mid_r,
			bool p_has_land, float p_land_x, float p_land_y, float p_land_z, float p_land_e, float p_land_r,
			float p_r, float p_g, float p_b);
	void lights_merge_fire(float p_x, float p_y, float p_z, float p_r, float p_g, float p_b,
			float p_energy, float p_add_energy, float p_range, float p_max_energy, float p_max_range, float p_merge_size);
	int lights_solve(const Vector3 &p_eye, int p_max_lights);
	PackedFloat32Array lights_get_out() const { return lights_out_; }

	// Vehicle Tracks
	bool tracks_needs_step(int64_t p_unit, float p_px, float p_py, float p_yaw) const;
	PackedFloat32Array tracks_step_vehicle(int64_t p_unit, float p_px, float p_py, float p_yaw,
			float p_speed, bool p_is_tank, const String &p_ground_kind, const Color &p_ground_color,
			float p_delta, float p_gy, float p_wet, const RID &p_tracks_mm_rid, const RID &p_dirt_mm_rid);
	PackedInt32Array tracks_tick(float p_delta, bool p_enabled, const RID &p_tracks_mm_rid, const RID &p_dirt_mm_rid);
	PackedInt64Array tracks_get_pruned_units() const { return pruned_units_; }
	void tracks_clear();
	double tracks_get_elapsed() const { return track_elapsed_; }
	double tracks_get_clock() const { return track_clock_; }
	int tracks_get_track_used() const { return track_used_; }
	int tracks_get_track_cursor() const { return track_cursor_; }
	int tracks_get_dirt_used() const { return dirt_used_; }
	int tracks_get_dirt_cursor() const { return dirt_cursor_; }
	PackedFloat32Array tracks_get_track_buffer() const { return track_buf_; }
	PackedFloat32Array tracks_get_dirt_buffer() const { return dirt_buf_; }
};

} // namespace godot
