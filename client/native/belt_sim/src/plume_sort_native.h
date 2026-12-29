#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native twin of machine_plumes.gd's hot loops:
// - Per-frame depth sort (_depth_sort_with_camera and _puff_world_pos)
// - Emitter stepping (activity ramp/wind-down, cadence, puff birth/physics, 20-float slot packing)
// - Nearby chunk scan candidate filtering and top-K selection

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <vector>

namespace godot {

class PlumeSortNative : public RefCounted {
	GDCLASS(PlumeSortNative, RefCounted)

	PackedFloat32Array out_;
	PackedInt32Array live_;
	PackedInt32Array sorted_;

	// Emitter state
	struct PlumeEmitter {
		String key;
		int32_t unit = 0;
		// 0 = smoke, 1 = dust, 2 = a prototype's smoke source: spread is its deviation, vy tiles a second, radial_kick
		// vy's deviation, wind_scale the wind (tiles a second), rise_accel what a tick leaves of vy, swirl_amp the
		// fades and ember the share of the life it grows in (machine_plumes.gd _upsert_source_emitter)
		uint8_t kind = 0;
		float style_kind = 0.0f;
		float spread = 0.0f;
		float r0 = 0.25f;
		float r1 = 1.6f;
		float life = 4.5f;
		float vy = 1.4f;
		float radial_kick = 0.0f;
		float wind_scale = 0.9f;
		float rise_accel = 0.10f;
		float swirl_amp = 0.35f;
		float rate = 3.0f;
		float ember = 0.4f;
		float tr = 0.2f, tg = 0.2f, tb = 0.2f, ta = 0.8f;
		float activity = 0.15f;
		bool working = true;
		float idle_target = 0.0f;
		float due = 0.0f;
		int32_t vent_idx = 0;
		float ramp_up = 1.4f;
		float wind_down = 2.0f;
		float alive = 0.0f; // (kind 2) puffs it may have at once (share_budget)
		std::vector<Vector3> vents;
		uint32_t gen = 1;
		int32_t active_pos = -1;
	};
	std::vector<PlumeEmitter> emitters_;
	std::vector<int32_t> emitter_active_;
	std::vector<int32_t> emitter_free_;
	float budget_x_ = 0.0f, budget_z_ = 0.0f, budget_ = 0.0f;
	uint32_t rng_state_ = 0x85EBCA6Bu;

	PackedFloat32Array emitted_puffs_; // 21 floats per emitted puff: 20 slot floats + life
	PackedStringArray erased_keys_;
	int cap_need_ = 0;

	// Scan candidates
	struct ScanCand {
		int32_t prio = 0;
		uint32_t qdist = 0;
		int32_t idx = 0;
		int32_t unit = 0;
	};
	std::vector<ScanCand> scan_cands_;
	float scan_fx_ = 0.0f;
	float scan_fy_ = 0.0f;
	float scan_r_sq_ = 0.0f;
	bool scan_unlimited_ = false;
	bool scan_only_working_ = true;
	int scan_max_b_ = 80;

	void share_budget(float p_rate_scale);
	PlumeEmitter *resolve_emitter(int64_t p_handle);
	const PlumeEmitter *resolve_emitter_const(int64_t p_handle) const;
	inline float randf_unit();
	inline float randf_range(float lo, float hi);

public:
	// MultiMesh buffer floats a slot: 12 transform (rows of basis x, y, z + origin), 4 colour, 4 custom.
	static constexpr int STRIDE = 20;

	// slots: STRIDE floats a slot. live: slot indices written (any order, repeats allowed).
	// params (doubles): cam_pos xyz, cam_fwd xyz, wxz xy, h_s, spd_s, wind_b, pol_life_mult, sim_time, cfg_wind_bend.
	// out_slots: slot count of the MultiMesh (the buffer returned by get_out has out_slots * STRIDE floats).
	// Returns how many puffs are drawn; the rest of get_out() is left as it was.
	int sort(const PackedFloat32Array &p_slots, const PackedInt32Array &p_live, const PackedFloat64Array &p_params, int p_out_slots);
	PackedFloat32Array get_out() const { return out_; }
	// The live list after dropping dead puffs: ascending, no repeats. Keep it for the next call.
	PackedInt32Array get_live() const { return live_; }
	// Slot indices in drawn order (back to front).
	PackedInt32Array get_sorted() const { return sorted_; }

	// Emitter lifecycle & stepping
	int64_t emitter_upsert(int64_t p_handle, const String &p_key, int p_unit, int p_kind,
			float p_style_kind, float p_spread, float p_r0, float p_r1, float p_life,
			float p_vy, float p_radial_kick, float p_wind_scale, float p_rise_accel,
			float p_swirl_amp, float p_rate, float p_ember, const Color &p_tint,
			bool p_working, float p_idle_target, float p_ramp_up, float p_wind_down,
			const PackedVector3Array &p_vents);
	void emitter_set_off(int64_t p_handle, float p_idle_target);
	void emitter_remove(int64_t p_handle);
	void emitter_clear();
	float emitter_activity(int64_t p_handle) const;
	void emitter_set_activity(int64_t p_handle, float p_activity);
	int step_emitters(float p_delta, float p_sim_time, bool p_cfg_enabled,
			float p_cfg_opacity_scale, float p_cfg_rate_scale, float p_cfg_drill_dust_scale,
			const PackedInt64Array &p_plunge_handles, const PackedFloat32Array &p_plunge_vals);
	PackedFloat32Array get_emitted_puffs() const { return emitted_puffs_; }
	PackedStringArray get_erased_keys() const { return erased_keys_; }
	int get_cap_need() const { return cap_need_; }
	// Whether this library knows emitter kind 2 (an older one doesn't have this method).
	bool has_sources() const { return true; }
	// How much see-through area the puffs of all sources together may have (square tiles; 0: no limit), and the middle
	// of the view, round which it is spent.
	void set_source_budget(float p_x, float p_z, float p_tiles2);

	// Nearby chunk scan & top-K selection
	void scan_begin(float p_focus_x, float p_focus_y, float p_r_sq, bool p_unlimited, bool p_only_working, int p_max_b);
	void scan_push_chunk(const PackedInt32Array &p_units, const PackedFloat32Array &p_pos_xy,
			const PackedInt32Array &p_prios, const PackedByteArray &p_working);
	PackedInt32Array scan_select();
	PackedInt32Array scan_select_arrays(const PackedInt32Array &p_prios, const PackedFloat32Array &p_d_sqs, int p_max_b);

protected:
	static void _bind_methods();
};

} // namespace godot
