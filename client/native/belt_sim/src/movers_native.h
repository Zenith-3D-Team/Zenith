#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// MoversNative: C++ hot-path engine for mover_records.gd, movers.gd, robot_swarm.gd,
// robot_items.gd, creatures.gd, demolishers.gd, and combat.gd.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/quaternion.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector4.hpp>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace godot {

class MoversNative : public RefCounted {
	GDCLASS(MoversNative, RefCounted)

public:
	static constexpr int FLOATS = 32; // MoverRecords.FLOATS
	static constexpr int STRIDE = 16; // MultiMesh floats an instance
	static constexpr int ROW = 1024;
	static constexpr int PER_ROW = ROW / 8; // 128 records per row
	static constexpr double EPOCH = 16384.0;
	static constexpr double IDLE_PERIOD = 200.0;
	static constexpr int MIGRATE_USEC = 300;
	static constexpr double TURN_RATE = 15.0;

	static constexpr int F_ODD = 1;
	static constexpr int F_HIDDEN = 2;
	static constexpr int F_BUILDER = 4;
	static constexpr int F_CARGO = 8;
	static constexpr int F_ANIMATED = 16;
	static constexpr int F_SIMULATED = 32;
	static constexpr int F_SIM_WORKING = 64;
	static constexpr int F_SIM_ORBIT = 128;
	static constexpr int F_SIM_NEXT_CARGO = 256;

	static constexpr double ROBOT_FULL_SPEED = 2.5;
	static constexpr double ROBOT_WORK_STILL = 0.3;
	static constexpr double ROBOT_ARMS_REACH = 0.6;
	static constexpr double ROBOT_GRIP_RATE = 4.5;

private:
	int last_skipped = 0;

	// M2: world.gd's rail index (_rail_grid) per chunk, as movers.gd last copied it.
	struct RailEntry {
		int kind = 0; // 0 ground, 1 elevated, 2 ramp
		Vector2 at;
		double third = 0.0; // reach squared, or a ramp's direction
	};
	struct RailChunk {
		std::unordered_map<int64_t, std::pair<int, int>> cells; // cell -> (start, count) in entries
		std::vector<RailEntry> entries;
	};
	std::unordered_map<int64_t, RailChunk> rail_chunks;
	double ramp_length = 16.0;
	double elevation = 4.5;
	double elevated_track = 4.45;
	double rail_cell = 4.0;
	double chunk_size = 32.0;
	double rail_height_of(const Vector2 &p, double was) const;

	// MoverRecords store state (per MoverRecords._store instance).
	std::vector<float> rec_data;
	std::vector<double> rec_ticks; // 5 per slot
	std::vector<int32_t> rec_epochs;
	std::vector<uint8_t> rec_live;
	std::vector<int32_t> rec_free;
	std::vector<int32_t> rec_migrate;
	int rec_rows = 0;
	int rec_used = 0;
	int rec_live_count = 0;
	int rec_epoch = 0;
	bool rec_dirty = false;
	bool rec_rows_changed = false;
	mutable bool rec_data_stale = false;
	mutable PackedFloat32Array rec_data_cache;
	double rec_tick = 0.0;
	double rec_rate = 60.0;
	double rec_seconds = 0.0;

	struct BarPlace {
		Vector3 foot;
		Vector3 dims;
		bool moving = false;
	};
	struct Bar {
		int64_t unit = 0;
		float ratio = 0.0f;
		bool shield = false;
		int row = 0;
	};
	std::unordered_map<int64_t, BarPlace> bar_places;
	std::vector<Bar> bars;
	size_t bars_next_known = 0;
	size_t bars_next_unknown = 0;
	bool bars_dirty = false;

	void rec_grow();
	void rec_set_epoch(int p_k);
	void rec_move_some();

	// movers.gd bulk mv ingest track table (GPU-drawn movers).
	struct MvTrack {
		int32_t unit = 0;
		int32_t proto_id = 0;
		int32_t fixed_x = 0;
		int32_t fixed_y = 0;
		int32_t last_orient = -1;
		int32_t slot = -1;
		int32_t rec_flags = 0;
		int32_t cell_x = (1 << 30);
		int32_t cell_z = 0;
		bool oriented = false;
		bool is_bot = false;
		bool is_creature = false;
		bool fogged = false;
		bool recorded = false;
		bool seen = false;
		int missing = 0;
		double to_tick = -1.0;
		double yaw_goal = 0.0;
		double key_gap = 2.0;
		double lag = -1.0;
		double walked = 0.0;
		double loop = 0.0;
		double height = 0.0;
		float k0 = 0.0f;
		float k1 = 0.0f;
		float k2 = 0.0f;
		double target_x = 0.0;
		double target_z = 0.0;
		double from_x = 0.0;
		double from_z = 0.0;
		std::vector<double> ticks;
		std::vector<double> spots_x;
		std::vector<double> spots_z;
	};
	std::unordered_map<int32_t, MvTrack> mv_tracks;

	// Creature poses cache (res://data/creature_poses.json).
	struct CreaturePose {
		Vector3 at;
		Vector3 to;
		Quaternion turn;
		double scale = 1.0;
	};
	std::unordered_map<std::string, CreaturePose> creature_poses;

	// Demolisher segment chain store (per demolishers.gd instance).
	struct DemPart {
		int32_t proto_id = 0;
		int32_t model_idx = -1;
		float from_x = 0.0f;
		float from_z = 0.0f;
		float to_x = 0.0f;
		float to_z = 0.0f;
		float from_yaw = 0.0f;
		float to_yaw = 0.0f;
		float cur_x = 0.0f;
		float cur_z = 0.0f;
		float cur_yaw = 0.0f;
		float scale = 1.0f;
	};
	struct DemUnit {
		std::vector<DemPart> parts;
	};
	std::unordered_map<int32_t, DemUnit> dem_units;
	std::vector<int32_t> dem_order;

protected:
	static void _bind_methods();

public:
	// --- Existing batch transform / query / rail APIs ---
	PackedFloat32Array write_xforms(const PackedFloat32Array &p_data, const PackedInt32Array &p_slots, int p_count,
			const PackedFloat32Array &p_buf, double p_c_even, double p_c_odd, double p_inv_rate, int p_mode);
	int skipped() const { return last_skipped; }
	PackedVector3Array positions(const PackedFloat32Array &p_data, const PackedInt32Array &p_slots, int p_count,
			double p_c_even, double p_c_odd, double p_rate);
	bool any_active(const PackedFloat32Array &p_data, const PackedInt32Array &p_slots, int p_count,
			double p_c_even, double p_c_odd, double p_inv_rate);

	// (lt-main-trim) robot_items.gd's per-frame check of the robots it draws carrying: the indices i with live[i] != 0
	// whose record (slots[i]) is a simulated robot on its loaded leg (cargo, not Leg 2's cargo state) with a leg 2
	// (its end after its start) that has begun on its clock: the cargo was let go. Was _sim_leg2_dropped, a slot at a time.
	PackedInt32Array cargo_dropped(const PackedFloat32Array &p_data, const PackedInt32Array &p_slots, const PackedByteArray &p_live,
			double p_c_even, double p_c_odd);

	// M2: world.gd rail_height for a batch. set_rail_params(ramp_length, elevation, elevated_track, cell, chunk);
	// set_rail_chunk(coord, cells [cx, cy, start, count]..., entries [kind, x, y, third]...) copies one
	// chunk's _rail_grid; rail_chunks_for(points) lists the chunks rail_height reads for them (x, y pairs).
	void set_rail_params(double p_ramp_length, double p_elevation, double p_elevated_track, double p_cell, double p_chunk);
	void set_rail_chunk(const Vector2i &p_coord, const PackedInt32Array &p_cells, const PackedFloat64Array &p_entries);
	void clear_rail_chunk(const Vector2i &p_coord);
	void clear_rails() { rail_chunks.clear(); }
	int rail_chunk_count() const { return (int)rail_chunks.size(); }
	PackedInt32Array rail_chunks_for(const PackedVector2Array &p_points) const;
	PackedFloat64Array rail_heights(const PackedVector2Array &p_points, const PackedFloat64Array &p_was) const;
	// Message ingest: an `mv` message's records as one flat run of 5 numbers each [unit, proto, x, y,
	// orientation] (movers.gd handle(): a `z` list's differences added up, a record of 4 numbers without an
	// orientation gets -1, records shorter than 4 skipped). `list`: JSON's Array of Arrays.
	PackedInt64Array mv_unpack(const Array &p_list, bool p_deltas);
	// The unit (first number) of every whole `stride` record of an `rb` list (Array or packed).
	PackedInt64Array rb_units(const Variant &p_list, int p_stride);

	// Debug/test: one record's transform (12 floats).
	PackedFloat32Array xform_of(const PackedFloat32Array &p_data, int p_slot, double p_c_even, double p_c_odd, double p_inv_rate);

	// --- MoverRecords C++ store ---
	int rec_alloc();
	void rec_reserve(int p_n);
	void rec_release(int p_slot);
	void rec_set_flag(int p_slot, int p_flag, bool p_on);
	void rec_write(int p_slot, const Array &p_spots, const Array &p_ticks, int p_flags, double p_height,
			double p_walked, double p_loop, double p_now, double p_lag0, double p_gap0, double p_gap_goal,
			double p_key_gap, double p_ease, double p_yaw0, double p_yaw_goal, double p_c0, double p_c1,
			double p_k0, double p_k1, double p_k2, double p_ext);
	void rec_write_raw(int p_slot, const double *p_sx, const double *p_sz, const double *p_st, int p_npts,
			int p_flags, double p_height, double p_walked, double p_loop, double p_now, double p_lag0,
			double p_gap0, double p_gap_goal, double p_key_gap, double p_ease, double p_yaw0, double p_yaw_goal,
			double p_c0, double p_c1, double p_k0, double p_k1, double p_k2, double p_ext);
	void rec_write_sim(int p_slot, const Vector2 &p_start, const Vector2 &p_end1, const Vector2 &p_end2,
			const Vector2 &p_err, double p_t_start, double p_t_arr1, double p_t_arr2, int p_flags,
			double p_height, double p_now, double p_yaw0, double p_leg1_yaw, double p_leg2_yaw,
			double p_c0, double p_c1, double p_bob_phase, double p_orbit_radius, double p_orbit_rate,
			double p_orbit_phase, double p_blend_decay, double p_hover_still_ticks, double p_speed_tpt);
	int rec_frame(double p_clock_tick, double p_ticks_a_second, double p_delta);
	PackedByteArray rec_upload_bytes();
	bool rec_is_data_stale() const { return rec_data_stale; }
	PackedFloat32Array rec_get_data() const;
	void rec_set_data(const PackedFloat32Array &p_data);
	int rec_get_rows() const { return rec_rows; }
	int rec_get_used() const { return rec_used; }
	int rec_get_live() const { return rec_live_count; }
	int rec_get_epoch() const { return rec_epoch; }
	double rec_get_tick() const { return rec_tick; }
	double rec_get_rate() const { return rec_rate; }
	double rec_get_seconds() const { return rec_seconds; }
	bool rec_get_dirty() const { return rec_dirty; }
	void rec_clear_dirty() { rec_dirty = false; }
	Vector2 rec_clocks() const;
	double rec_last_tick(int p_slot) const;
	double rec_lag_at(int p_slot, double p_t) const;
	double rec_yaw_at(int p_slot, double p_t) const;
	Vector2 rec_robot_carry(int p_slot) const;
	Vector3 rec_position(int p_slot) const;
	Dictionary rec_state(int p_slot) const;
	int rec_flags(int p_slot) const;

	// Store-backed batch operations (zero PackedFloat32Array data copy).
	bool store_any_active(const PackedInt32Array &p_slots, int p_count, double p_c_even, double p_c_odd, double p_inv_rate) const;
	PackedFloat32Array store_write_xforms(const PackedInt32Array &p_slots, int p_count,
			const PackedFloat32Array &p_buf, double p_c_even, double p_c_odd, double p_inv_rate, int p_mode);
	PackedVector3Array store_positions(const PackedInt32Array &p_slots, int p_count,
			double p_c_even, double p_c_odd, double p_rate) const;
	PackedInt32Array store_find_sim_leg2_dropped(const PackedInt32Array &p_slots, int p_count,
			double p_c_even, double p_c_odd) const;

	// --- Bulk `mv` ingest for movers.gd ---
	void mv_register(int p_unit, int p_proto_id, int p_fixed_x, int p_fixed_y, int p_last_orient,
			bool p_oriented, int p_slot, int p_rec_flags, double p_height, const Vector4 &p_kind,
			double p_to_tick, double p_yaw_goal, double p_key_gap, double p_lag, double p_walked,
			bool p_fogged, bool p_recorded, bool p_is_bot, bool p_is_creature, const Array &p_ticks,
			const Array &p_spots, const Vector3 &p_target, const Vector3 &p_from, int p_cell_x, int p_cell_z);
	void mv_unregister(int p_unit);
	void mv_clear();
	void mv_set_fogged(int p_unit, bool p_fogged);
	void mv_set_slot(int p_unit, int p_slot, int p_rec_flags, const Vector4 &p_kind);
	double mv_get_to_tick(int p_unit) const;
	void mv_set_to_tick(int p_unit, double p_v);
	double mv_get_yaw_goal(int p_unit) const;
	void mv_set_yaw_goal(int p_unit, double p_v);
	Vector3 mv_get_target(int p_unit) const;
	void mv_set_target(int p_unit, const Vector3 &p_v);
	Vector3 mv_get_from(int p_unit) const;
	Vector2i mv_get_fixed(int p_unit) const;
	int mv_get_last_orient(int p_unit) const;
	bool mv_get_oriented(int p_unit) const;
	double mv_get_lag(int p_unit) const;
	double mv_get_walked(int p_unit) const;
	double mv_get_key_gap(int p_unit) const;
	Array mv_get_ticks(int p_unit) const;
	Array mv_get_spots(int p_unit) const;
	bool mv_was_seen(int p_unit) const;
	double mv_speed_of(int p_unit) const;
	PackedInt32Array mv_end_frame(int p_missing_frames);
	Array mv_ingest(const Variant &p_list, bool p_deltas, int p_puppet_unit, double p_tick,
			double p_stale_gap, double p_now, double p_clock_gap, double p_gap_goal, double p_ease,
			double p_delay_sends, double p_teleport, double p_train_speed, double p_still_ticks,
			double p_grid_size, bool p_fogging, const Ref<MoversNative> &p_store);

	// --- robot_swarm.gd + docking ---
	PackedFloat32Array robot_write_identity(const PackedInt32Array &p_slots, int p_count,
			const PackedFloat32Array &p_buf) const;
	double robot_hinge_radius(const PackedVector3Array &p_verts, const Vector3 &p_pivot) const;
	Array robot_step_sparks(const Ref<MoversNative> &p_store, const PackedFloat32Array &p_data,
			const PackedInt32Array &p_slots, const PackedByteArray &p_hidden,
			const PackedFloat32Array &p_timers, int p_count, double p_step, double p_spark_every,
			double p_work_still, double p_now_tick, double p_inv_rate, uint32_t p_seed) const;
	Array robot_step_charge_sparks(const Ref<MoversNative> &p_store, const PackedFloat32Array &p_data,
			const PackedInt32Array &p_slots, const PackedByteArray &p_charging,
			const PackedByteArray &p_hidden, const PackedFloat32Array &p_timers, int p_count,
			double p_step, double p_charge_every, uint32_t p_seed) const;
	PackedFloat32Array step_docking_batch(const PackedFloat32Array &p_in, double p_delta,
			double p_arc_lift, double p_end_scale) const;

	// --- robot_items.gd ---
	PackedFloat32Array pack_robot_items_batch(const Ref<MoversNative> &p_store, const PackedFloat32Array &p_data,
			const PackedInt32Array &p_slots, int p_count, const PackedFloat32Array &p_yz,
			const PackedFloat32Array &p_kp, bool p_write_custom, const PackedFloat32Array &p_buf,
			double p_c_even, double p_c_odd, double p_inv_rate, const PackedFloat32Array &p_drop_ages,
			const PackedVector3Array &p_drop_starts, const PackedFloat32Array &p_drop_end_ys,
			const PackedFloat32Array &p_drop_yaws, const PackedFloat32Array &p_drop_scales,
			double p_drop_dur, double p_drop_spin);
	PackedFloat32Array pack_robot_item_drops(const PackedFloat32Array &p_buf, int p_offset_count,
			const PackedFloat32Array &p_drop_ages, const PackedVector3Array &p_drop_starts,
			const PackedFloat32Array &p_drop_end_ys, const PackedFloat32Array &p_drop_yaws,
			const PackedFloat32Array &p_drop_scales, double p_drop_dur, double p_drop_spin) const;
	AABB robot_batch_bounds(const PackedFloat32Array &p_buf, int p_total, double p_kind_pad) const;

	// --- creatures.gd ---
	PackedFloat32Array pack_creature_walkers_identity(const PackedInt32Array &p_slots, int p_count,
			int p_cell_x, int p_cell_y, double p_live_cell, const PackedFloat32Array &p_buf) const;
	PackedFloat32Array combine_creature_layer_buf(const PackedFloat32Array &p_walkers_buf, int p_walkers_count,
			const PackedFloat32Array &p_posed_buf, int p_instance_count) const;
	PackedFloat32Array pad_mm_buffer(const PackedFloat32Array &p_buf, int p_instance_count, int p_stride) const;
	void register_creature_pose(const String &p_name, const Vector3 &p_at, const Vector3 &p_to,
			const Quaternion &p_turn, double p_scale);
	void clear_creature_poses();
	Transform3D creature_posed_body(const Transform3D &p_xf, const String &p_pose_model,
			double p_amount, double p_scale) const;
	Array creature_pack_corpses_and_puddles(const Array &p_xforms, const PackedFloat32Array &p_born,
			const PackedFloat32Array &p_life, const PackedInt32Array &p_model_idx,
			const PackedInt32Array &p_puddle_idx, const PackedFloat32Array &p_sizes,
			const PackedFloat32Array &p_lifts, int p_num_models, int p_num_puddles,
			double p_clock, double p_corpse_sink) const;

	// --- demolishers.gd ---
	void demolisher_sync_unit(int p_unit, const PackedInt32Array &p_protos, const PackedVector2Array &p_positions,
			const PackedFloat32Array &p_orients, const PackedInt32Array &p_model_indices,
			const PackedFloat32Array &p_scales, double p_head_lead, double p_teleport);
	void demolisher_retain_units(const PackedInt32Array &p_active_units);
	void demolisher_remove_unit(int p_unit);
	void demolisher_clear();
	int demolisher_count() const { return (int)dem_units.size(); }
	Array demolisher_step_and_pack(double p_t, int p_num_models);
	Array demolisher_parts_of(int p_unit) const;

	// --- combat.gd ---
	// combat.gd: Factorio's health and shield bars, one quad of pips a bar (health_pips.gdshader), 16 floats an instance:
	// the transform, then (pips, filled, colour, 0). What stands still is kept here from one `hp` message to the next.
	// Called on the movers' record store, whose slots `pack_health_pips` reads.
	//
	// The bars heard: unit -> 0..1 for health and for shields. Returns the units to be told apart: every one said to move
	// (bars_moving), up to `most` whose place isn't known, and `again` of the known ones, in turn, in case they changed.
	PackedInt64Array bars_heard(const Dictionary &p_health, const Dictionary &p_shields, int p_most, int p_again);
	// `dims`: how far the entity reaches from its foot towards the camera in x and in z, and its width. Width 0: not drawn.
	void bars_place(int64_t p_unit, const Vector3 &p_foot, const Vector3 &p_dims);
	void bars_moving(int64_t p_unit);
	void bars_remove(int64_t p_unit);
	void bars_clear();
	int bars_count();
	// Whether what stands still changed since the last bars_pack.
	bool bars_changed() const { return bars_dirty; }
	PackedFloat32Array bars_pack(const Basis &p_cam_basis, int p_capacity);
	// The bars of what moves: each at its record's place (`slots`), at `feet` for a slot of -1, nowhere for -2. `dims`: 4 a
	// bar, the reach in x and in z (z below 0: x all round), the width and which row the bar is on. `kinds` 1: a shield.
	PackedFloat32Array pack_health_pips(const Basis &p_cam_basis, const PackedVector3Array &p_feet, const PackedInt32Array &p_slots,
			const PackedFloat32Array &p_dims, const PackedFloat32Array &p_ratios, const PackedByteArray &p_kinds, int p_capacity) const;
	// stickers.gd: the cards of one kind of sticker, placed as the bars are. `owners`: 6 a sticker (half width, lowest,
	// highest, seed, ticks left, how far towards the camera); `counts` cards each. 20 floats an instance: transform, colour,
	// (frame, 0, 0, 0).
	PackedFloat32Array pack_stickers(const PackedVector3Array &p_feet, const PackedInt32Array &p_slots,
			const PackedFloat32Array &p_owners, const PackedInt32Array &p_counts, const Vector3 &p_eye, const Vector2 &p_size,
			const Color &p_tint, int p_frames, double p_frame, double p_elapsed, int p_capacity) const;
	Array pack_health_bars(const Basis &p_cam_basis, const PackedVector3Array &p_positions,
			const PackedFloat32Array &p_ratios, const Vector2 &p_bar_size, int p_capacity) const;
};

} // namespace godot
