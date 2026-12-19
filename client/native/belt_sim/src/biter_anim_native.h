#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native batch animation math for the Immersive Enemies add-on's biter/spitter/wriggler
// live lean, turn banking, acceleration/attack pitch, and hit-flinch jolts.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

class BiterAnimNative : public RefCounted {
	GDCLASS(BiterAnimNative, RefCounted)

public:
	static constexpr int OVERRIDE_STRIDE = 9; // pitch, roll, yaw_offset, ox, oy, oz, gait_mul, bite_mul, ttl
	static constexpr int XFORM_STRIDE = 12; // 3x4 Transform3D row-major floats

private:
	struct UnitState {
		bool init = false;
		float prev_yaw = 0.0f;
		float prev_speed = 0.0f;
		float roll = 0.0f;
		float pitch = 0.0f;
		float flinch_t = 0.0f;
		Vector3 flinch_dir;
		float flinch_str = 1.0f;
		float last_seen = 0.0f;
	};

	float clock = 0.0f;
	uint64_t rng_state = 0x9E3779B97F4A7C15ULL;
	std::unordered_map<int64_t, UnitState> units;
	PackedInt64Array out_units;
	PackedFloat32Array out_overrides;
	PackedFloat32Array out_xforms;
	PackedStringArray out_seen_protos;

	StringName sn_name;
	StringName sn_unit;
	StringName sn_pos;
	StringName sn_yaw;
	StringName sn_speed;
	StringName sn_attacking;

	std::vector<int64_t> scratch_units;
	std::vector<float> scratch_overrides;
	std::vector<float> scratch_xforms;

	float randf();
	void prune_stale();
	void commit_scratch();
	int step_one(int64_t p_unit, const String &p_proto, const Vector3 &p_pos, float p_yaw, float p_speed,
			bool p_attacking, float p_step_dt, const Vector2 &p_focus, float p_max_d2);

protected:
	static void _bind_methods();

public:
	BiterAnimNative();

	void clear();
	void set_seed(int64_t p_seed);
	void on_died(int64_t p_unit);
	int unit_count() const { return (int)units.size(); }
	bool has_unit(int64_t p_unit) const { return units.find(p_unit) != units.end(); }

	bool is_supported(const String &p_proto) const;
	double tier_gait(const String &p_proto) const;
	double tier_bite(const String &p_proto) const;
	double tier_flinch_scale(const String &p_proto) const;

	bool on_damaged(int64_t p_unit, const String &p_proto, const Vector3 &p_pos, bool p_has_cause,
			const Vector3 &p_cause_pos, const String &p_damage_type, int p_dmg, const String &p_src,
			double p_rand_angle = -1.0);

	// Batch step from parallel packed arrays. Returns the number of emitted unit overrides.
	int step_batch(double p_step_dt, const Vector2 &p_focus, const PackedInt64Array &p_units,
			const PackedStringArray &p_protos, const PackedVector3Array &p_positions,
			const PackedFloat32Array &p_yaws, const PackedFloat32Array &p_speeds,
			const PackedByteArray &p_attacking);

	// Convenience batch step directly from api.creatures.list_live(...) Dictionary entries.
	int step_entries(double p_step_dt, const Vector2 &p_focus, const Array &p_entries);

	PackedInt64Array last_units() const { return out_units; }
	PackedFloat32Array last_overrides() const { return out_overrides; }
	PackedFloat32Array last_xforms() const { return out_xforms; }
	PackedStringArray last_seen_protos() const { return out_seen_protos; }
};

} // namespace godot
