#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native heavy CPU work for the Immersive Weather add-on:
// - Procedural PCM DSP audio sample synthesis (puddle spray loop, heavy/light impacts, storm wind roar/rush)
//   and PackedFloat32Array -> 16-bit PCM / AudioStreamWAV helpers.
// - CPU mirror of weather_surface.gdshaderinc FBM puddle depth in the shader's 32-bit numbers (without the soil's
//   small hollows) & 20-float MultiMesh buffer packing.
// - Jagged lightning bolt midpoint displacement & indexed ribbon triangle mesh generation.

#include <godot_cpp/classes/audio_stream_wav.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>

namespace godot {

class WeatherNative : public RefCounted {
	GDCLASS(WeatherNative, RefCounted)

public:
	static constexpr int PUDDLE_STRIDE = 20; // 3x4 Transform3D + Color + CustomData

private:
	uint64_t rng_state = 0x517CC1B727220A95ULL;
	PackedFloat32Array puddle_buf;
	int puddle_cap = 0;
	int puddle_write_head = 0;
	int puddle_written = 0;

	float next_randf();

protected:
	static void _bind_methods();

public:
	void set_seed(int64_t p_seed);

	// --- Audio PCM DSP synthesis (thread-safe, stateless) ---
	PackedFloat32Array synth_spray_loop(int64_t p_seed, int p_rate = 22050, double p_seconds = 4.5) const;
	PackedFloat32Array synth_heavy_impact(int64_t p_seed, int p_variant = 0, int p_rate = 22050, double p_seconds = 0.55) const;
	PackedFloat32Array synth_light_impact(int64_t p_seed, int p_variant = 0, int p_rate = 22050, double p_seconds = 0.40) const;
	PackedFloat32Array synth_wind_layer(int p_kind, double p_seconds = 13.0, int p_rate = 11025, int64_t p_seed = 1) const;

	PackedByteArray float_to_pcm16(const PackedFloat32Array &p_samples) const;
	Ref<AudioStreamWAV> make_wav(const PackedFloat32Array &p_samples, int p_rate = 22050, bool p_stereo = false,
			bool p_loop = false) const;

	Ref<AudioStreamWAV> make_spray_loop_wav(int64_t p_seed, int p_rate = 22050, double p_seconds = 4.5) const;
	Ref<AudioStreamWAV> make_heavy_impact_wav(int64_t p_seed, int p_variant = 0, int p_rate = 22050,
			double p_seconds = 0.55) const;
	Ref<AudioStreamWAV> make_light_impact_wav(int64_t p_seed, int p_variant = 0, int p_rate = 22050,
			double p_seconds = 0.40) const;
	Ref<AudioStreamWAV> make_wind_layer_wav(int p_kind, double p_seconds = 13.0, int p_rate = 11025,
			int64_t p_seed = 1) const;

	// --- FBM puddle depth & MultiMesh buffer packing ---
	double hash12(double p_x, double p_y) const;
	double vnoise(double p_x, double p_y) const;
	double fbm3(double p_x, double p_y) const;
	// p_is_floor: 1 on paving, where the shader's puddles reach a little further; 0 on soil, and when it isn't known
	// (never water where none is drawn).
	double puddle_depth_at(double p_x, double p_z, double p_puddle_amt, double p_puddle_scale,
			double p_hill_nrm_y = 1.0, double p_is_floor = 0.0) const;
	PackedFloat32Array puddle_depth_batch(const PackedVector2Array &p_xz, double p_puddle_amt,
			double p_puddle_scale, const PackedFloat32Array &p_hill_nrm_y = PackedFloat32Array()) const;

	void setup_puddle_ring(int p_capacity = 1600);
	void clear_puddle_ring();
	int emit_puddle_particle(const Vector3 &p_pos, const Vector3 &p_vel, double p_size, double p_life,
			int p_kind, double p_weight, double p_clock);
	PackedFloat32Array pack_puddle_splashes(const PackedVector3Array &p_positions, const PackedVector3Array &p_velocities,
			const PackedFloat32Array &p_sizes, const PackedFloat32Array &p_lives, const PackedInt32Array &p_kinds,
			const PackedFloat32Array &p_weights, double p_clock,
			const PackedFloat32Array &p_seeds = PackedFloat32Array()) const;

	PackedFloat32Array puddle_buffer() const { return puddle_buf; }
	int puddle_head() const { return puddle_write_head; }
	int puddle_capacity() const { return puddle_cap; }
	int puddle_count() const { return puddle_written; }

	// --- Lightning jagged bolt path & indexed ribbon mesh generation ---
	double bolt_strength(double p_age, double p_phase) const;
	PackedVector3Array jagged_path(const Vector3 &p_a, const Vector3 &p_b, int p_levels = 5,
			double p_jitter = 0.30, int64_t p_seed = 1) const;
	Array build_bolt_paths(const Vector3 &p_ground, int64_t p_seed = 1, int p_detail = 5,
			double p_jitter = 0.30) const;
	Array build_bolt_mesh(const Array &p_paths, const Vector3 &p_eye, double p_strength,
			double p_glow_width = 1.45, double p_core_width = 0.20,
			const Color &p_glow_color = Color(0.32f, 0.62f, 1.0f, 1.0f),
			const Color &p_core_color = Color(0.88f, 0.95f, 1.0f, 1.0f)) const;
	Array build_bolts_mesh(const Array &p_bolts_paths, const PackedFloat32Array &p_strengths, const Vector3 &p_eye,
			double p_glow_width = 1.45, double p_core_width = 0.20,
			const Color &p_glow_color = Color(0.32f, 0.62f, 1.0f, 1.0f),
			const Color &p_core_color = Color(0.88f, 0.95f, 1.0f, 1.0f)) const;
};

} // namespace godot
