#include "weather_native.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/vector2.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

using namespace godot;

namespace {

constexpr float PI_F = 3.14159265358979323846f;
constexpr float TAU_F = 6.28318530717958647692f;
constexpr double TAU_D = 6.28318530717958647692;

constexpr float SHARED_STEREO = 0.35f;
constexpr float SPRAY_TARGET_RMS = 0.18f;
constexpr float IMPACT_TARGET_PEAK = 0.88f;
constexpr float MAX_PEAK = 0.95f;
constexpr float WIND_SHARED = 0.4f;
constexpr float WIND_TARGET_RMS = 0.16f;

constexpr float BOLT_LIFE = 0.55f;
constexpr float BOLT_HEIGHT_MIN = 65.0f;
constexpr float BOLT_HEIGHT_MAX = 95.0f;
constexpr float BOLT_FORK_LENGTH = 0.38f;

inline float clampf_(float v, float lo, float hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline double clampd_(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline float smoothstep_(float e0, float e1, float x) {
	const float denom = e1 - e0;
	if (std::fabs(denom) < 1e-12f) {
		return x >= e1 ? 1.0f : 0.0f;
	}
	const float t = clampf_((x - e0) / denom, 0.0f, 1.0f);
	return t * t * (3.0f - 2.0f * t);
}

inline double smoothstepd_(double e0, double e1, double x) {
	const double denom = e1 - e0;
	if (std::fabs(denom) < 1e-12) {
		return x >= e1 ? 1.0 : 0.0;
	}
	const double t = clampd_((x - e0) / denom, 0.0, 1.0);
	return t * t * (3.0 - 2.0 * t);
}

inline double lerpd_(double a, double b, double t) {
	return a + (b - a) * t;
}

inline double fractd_(double x) {
	return x - std::floor(x);
}

inline double fposmodd_(double x, double m) {
	double r = std::fmod(x, m);
	if (r < 0.0) {
		r += m;
	}
	return r;
}

struct LocalRng {
	uint64_t state;
	explicit LocalRng(int64_t p_seed) {
		state = (uint64_t)p_seed;
		if (state == 0) {
			state = 0x9E3779B97F4A7C15ULL;
		}
		// Warm up 2 steps so small sequential seeds diverge cleanly.
		next_u32();
		next_u32();
	}
	uint32_t next_u32() {
		uint64_t x = state;
		x ^= x >> 12;
		x ^= x << 25;
		x ^= x >> 27;
		state = x;
		return (uint32_t)((x * 0x2545F4914F6CDD1DULL) >> 32);
	}
	float randf() {
		return (float)(next_u32() >> 8) * (1.0f / 16777216.0f);
	}
	float randf_range(float lo, float hi) {
		return lo + (hi - lo) * randf();
	}
	int randi_range(int lo, int hi) {
		if (hi <= lo) {
			return lo;
		}
		return lo + (int)(next_u32() % (uint32_t)(hi - lo + 1));
	}
};

void spray_channel_dsp(int p_n, int p_rate, double p_seconds, LocalRng &r_rng,
		const std::vector<float> &p_shared, std::vector<float> &r_out) {
	std::vector<float> x((size_t)p_n);
	const float own = 1.0f - SHARED_STEREO;
	for (int i = 0; i < p_n; i++) {
		x[(size_t)i] = p_shared[(size_t)i] * SHARED_STEREO + (r_rng.randf() * 2.0f - 1.0f) * own;
	}

	std::vector<float> patter_raw((size_t)p_n, 0.0f);
	const int drop_count = std::max(1, (int)(p_seconds * 68.0));
	for (int d = 0; d < drop_count; d++) {
		const int idx = (int)(r_rng.next_u32() % (uint32_t)p_n);
		patter_raw[(size_t)idx] += r_rng.randf_range(0.35f, 1.0f);
	}

	std::vector<float> env((size_t)p_n, 0.0f);
	const float a_fast = std::exp(-TAU_F * 75.0f / (float)p_rate);
	const float a_slow = std::exp(-TAU_F * 11.0f / (float)p_rate);
	float ef = 0.0f;
	float es = 0.0f;
	for (int pass = 0; pass < 2; pass++) {
		for (int i = 0; i < p_n; i++) {
			ef = patter_raw[(size_t)i] * (1.0f - a_fast) + ef * a_fast;
			es = (ef + 0.15f * std::fabs(x[(size_t)i])) * (1.0f - a_slow) + es * a_slow;
			env[(size_t)i] = ef * 0.55f + es * 0.45f;
		}
	}

	double env_sum = 0.0;
	for (int i = 0; i < p_n; i++) {
		env_sum += (double)env[(size_t)i];
	}
	const float env_mean = std::max((float)(env_sum / (double)p_n), 1e-6f);

	const float hp_hiss = std::exp(-TAU_F * 900.0f / (float)p_rate);
	const float lp_hiss = std::exp(-TAU_F * 4800.0f / (float)p_rate);
	float hs1 = 0.0f, hs2 = 0.0f, ls1 = 0.0f, ls2 = 0.0f;

	const float hp_body = std::exp(-TAU_F * 180.0f / (float)p_rate);
	const float lp_body = std::exp(-TAU_F * 650.0f / (float)p_rate);
	float hb1 = 0.0f, hb2 = 0.0f, lb1 = 0.0f, lb2 = 0.0f;

	r_out.resize((size_t)p_n);
	for (int pass = 0; pass < 2; pass++) {
		for (int i = 0; i < p_n; i++) {
			const float xi = x[(size_t)i];
			hs1 = xi * (1.0f - hp_hiss) + hs1 * hp_hiss;
			const float h1 = xi - hs1;
			hs2 = h1 * (1.0f - hp_hiss) + hs2 * hp_hiss;
			const float h2 = h1 - hs2;
			ls1 = h2 * (1.0f - lp_hiss) + ls1 * lp_hiss;
			ls2 = ls1 * (1.0f - lp_hiss) + ls2 * lp_hiss;

			hb1 = xi * (1.0f - hp_body) + hb1 * hp_body;
			const float b1 = xi - hb1;
			hb2 = b1 * (1.0f - hp_body) + hb2 * hp_body;
			const float b2 = b1 - hb2;
			lb1 = b2 * (1.0f - lp_body) + lb1 * lp_body;
			lb2 = lb1 * (1.0f - lp_body) + lb2 * lp_body;

			const float p_norm = clampf_(env[(size_t)i] / env_mean, 0.2f, 2.2f);
			const float mod_hiss = 0.60f + 0.42f * p_norm;
			const float mod_body = 0.78f + 0.22f * p_norm;
			r_out[(size_t)i] = ls2 * 0.74f * mod_hiss + lb2 * 0.62f * mod_body;
		}
	}
}

void wind_channel_dsp(int p_kind, int p_n, int p_rate, LocalRng &r_rng,
		const std::vector<float> &p_shared, std::vector<float> &r_out) {
	std::vector<float> x((size_t)p_n);
	const float own = 1.0f - WIND_SHARED;
	for (int i = 0; i < p_n; i++) {
		x[(size_t)i] = p_shared[(size_t)i] * WIND_SHARED + (r_rng.randf() * 2.0f - 1.0f) * own;
	}

	r_out.resize((size_t)p_n);
	if (p_kind == 0) {
		const float a1 = std::exp(-TAU_F * 150.0f / (float)p_rate);
		const float a2 = std::exp(-TAU_F * 520.0f / (float)p_rate);
		const float a3 = std::exp(-TAU_F * 50.0f / (float)p_rate);
		float s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
		for (int pass = 0; pass < 2; pass++) {
			for (int i = 0; i < p_n; i++) {
				s1 = x[(size_t)i] * (1.0f - a1) + s1 * a1;
				s2 = s1 * (1.0f - a2) + s2 * a2;
				s3 = s2 * (1.0f - a3) + s3 * a3;
				r_out[(size_t)i] = s2 - s3;
			}
		}
	} else {
		const float w0 = TAU_F * 650.0f / (float)p_rate;
		const float alpha = std::sin(w0) / (2.0f * 0.7f);
		const float a0 = 1.0f + alpha;
		const float b0 = alpha / a0;
		const float b2 = -alpha / a0;
		const float c1 = -2.0f * std::cos(w0) / a0;
		const float c2 = (1.0f - alpha) / a0;
		const float lp = std::exp(-TAU_F * 2600.0f / (float)p_rate);
		float x1 = 0.0f, x2 = 0.0f, y1 = 0.0f, y2 = 0.0f, s = 0.0f;
		for (int pass = 0; pass < 2; pass++) {
			for (int i = 0; i < p_n; i++) {
				const float xi = x[(size_t)i];
				const float yi = b0 * xi + b2 * x2 - c1 * y1 - c2 * y2;
				x2 = x1;
				x1 = xi;
				y2 = y1;
				y1 = yi;
				s = yi * (1.0f - lp) + s * lp;
				r_out[(size_t)i] = s;
			}
		}
	}
}

void write_puddle_slot(float *p_dst, const Vector3 &p_pos, const Vector3 &p_vel, float p_size, float p_life,
		int p_kind, float p_weight, float p_clock, float p_seed) {
	// Transform3D(Basis::IDENTITY, p_pos): 3x4 row-major
	p_dst[0] = 1.0f;
	p_dst[1] = 0.0f;
	p_dst[2] = 0.0f;
	p_dst[3] = p_pos.x;
	p_dst[4] = 0.0f;
	p_dst[5] = 1.0f;
	p_dst[6] = 0.0f;
	p_dst[7] = p_pos.y;
	p_dst[8] = 0.0f;
	p_dst[9] = 0.0f;
	p_dst[10] = 1.0f;
	p_dst[11] = p_pos.z;
	// Color (vx, vy, vz, w)
	p_dst[12] = clampf_(p_vel.x / 24.0f + 0.5f, 0.0f, 1.0f);
	p_dst[13] = clampf_(p_vel.y / 24.0f + 0.5f, 0.0f, 1.0f);
	p_dst[14] = clampf_(p_vel.z / 24.0f + 0.5f, 0.0f, 1.0f);
	p_dst[15] = clampf_(p_weight, 0.0f, 1.0f);
	// Custom data (clock, life, size, kind + seed)
	p_dst[16] = p_clock;
	p_dst[17] = p_life;
	p_dst[18] = p_size;
	p_dst[19] = (float)p_kind + p_seed;
}

void append_ribbon_seg(std::vector<Vector3> &r_verts, std::vector<Vector2> &r_uvs,
		std::vector<Color> &r_colors, std::vector<int32_t> &r_indices,
		const Vector3 &p_p, const Vector3 &p_q, float p_width, const Color &p_col, const Vector3 &p_eye) {
	const Vector3 mid = (p_p + p_q) * 0.5f;
	const Vector3 cross = (p_q - p_p).cross(p_eye - mid);
	if (cross.length_squared() < 1e-8f) {
		return;
	}
	const Vector3 side = cross.normalized() * (p_width * 0.5f);
	const int32_t base = (int32_t)r_verts.size();

	r_verts.push_back(p_p - side);
	r_verts.push_back(p_p + side);
	r_verts.push_back(p_q + side);
	r_verts.push_back(p_q - side);

	r_uvs.push_back(Vector2(0.0f, 0.0f));
	r_uvs.push_back(Vector2(1.0f, 0.0f));
	r_uvs.push_back(Vector2(1.0f, 1.0f));
	r_uvs.push_back(Vector2(0.0f, 1.0f));

	r_colors.push_back(p_col);
	r_colors.push_back(p_col);
	r_colors.push_back(p_col);
	r_colors.push_back(p_col);

	r_indices.push_back(base + 0);
	r_indices.push_back(base + 1);
	r_indices.push_back(base + 2);
	r_indices.push_back(base + 0);
	r_indices.push_back(base + 2);
	r_indices.push_back(base + 3);
}

void append_bolt_to_buffers(const Array &p_paths, const Vector3 &p_eye, float p_strength,
		float p_glow_width, float p_core_width, const Color &p_glow_color, const Color &p_core_color,
		std::vector<Vector3> &r_verts, std::vector<Vector2> &r_uvs,
		std::vector<Color> &r_colors, std::vector<int32_t> &r_indices) {
	const int path_count = (int)p_paths.size();
	for (int i = 0; i < path_count; i++) {
		const Variant &pv = p_paths[i];
		if (pv.get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		const PackedVector3Array path = pv;
		const int pn = (int)path.size();
		if (pn < 2) {
			continue;
		}
		const float thin = (i == 0) ? 1.0f : 0.52f;
		const float glow_a = clampf_(0.38f * p_strength * thin, 0.0f, 1.0f);
		const float core_a = clampf_(p_strength * thin, 0.0f, 1.0f);
		const Color g_col(p_glow_color.r, p_glow_color.g, p_glow_color.b, glow_a);
		const Color c_col(p_core_color.r, p_core_color.g, p_core_color.b, core_a);
		const float g_w = p_glow_width * thin;
		const float c_w = p_core_width * thin;

		const Vector3 *pts = path.ptr();
		for (int j = 0; j < pn - 1; j++) {
			const Vector3 &p = pts[j];
			const Vector3 &q = pts[j + 1];
			append_ribbon_seg(r_verts, r_uvs, r_colors, r_indices, p, q, g_w, g_col, p_eye);
			append_ribbon_seg(r_verts, r_uvs, r_colors, r_indices, p, q, c_w, c_col, p_eye);
		}
	}
}

Array finalize_mesh_arrays(const std::vector<Vector3> &p_verts, const std::vector<Vector2> &p_uvs,
		const std::vector<Color> &p_colors, const std::vector<int32_t> &p_indices) {
	if (p_verts.empty() || p_indices.empty()) {
		return Array();
	}
	PackedVector3Array verts;
	PackedVector2Array uvs;
	PackedColorArray cols;
	PackedInt32Array idx;

	const int64_t nv = (int64_t)p_verts.size();
	const int64_t ni = (int64_t)p_indices.size();
	verts.resize(nv);
	uvs.resize(nv);
	cols.resize(nv);
	idx.resize(ni);

	std::memcpy(verts.ptrw(), p_verts.data(), (size_t)nv * sizeof(Vector3));
	std::memcpy(uvs.ptrw(), p_uvs.data(), (size_t)nv * sizeof(Vector2));
	std::memcpy(cols.ptrw(), p_colors.data(), (size_t)nv * sizeof(Color));
	std::memcpy(idx.ptrw(), p_indices.data(), (size_t)ni * sizeof(int32_t));

	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = verts;
	arrays[Mesh::ARRAY_TEX_UV] = uvs;
	arrays[Mesh::ARRAY_COLOR] = cols;
	arrays[Mesh::ARRAY_INDEX] = idx;
	return arrays;
}

} // namespace

void WeatherNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_seed", "seed"), &WeatherNative::set_seed);

	ClassDB::bind_method(D_METHOD("synth_spray_loop", "seed", "rate", "seconds"),
			&WeatherNative::synth_spray_loop, DEFVAL(22050), DEFVAL(4.5));
	ClassDB::bind_method(D_METHOD("synth_heavy_impact", "seed", "variant", "rate", "seconds"),
			&WeatherNative::synth_heavy_impact, DEFVAL(0), DEFVAL(22050), DEFVAL(0.55));
	ClassDB::bind_method(D_METHOD("synth_light_impact", "seed", "variant", "rate", "seconds"),
			&WeatherNative::synth_light_impact, DEFVAL(0), DEFVAL(22050), DEFVAL(0.40));
	ClassDB::bind_method(D_METHOD("synth_wind_layer", "kind", "seconds", "rate", "seed"),
			&WeatherNative::synth_wind_layer, DEFVAL(13.0), DEFVAL(11025), DEFVAL(1));

	ClassDB::bind_method(D_METHOD("float_to_pcm16", "samples"), &WeatherNative::float_to_pcm16);
	ClassDB::bind_method(D_METHOD("make_wav", "samples", "rate", "stereo", "loop"),
			&WeatherNative::make_wav, DEFVAL(22050), DEFVAL(false), DEFVAL(false));

	ClassDB::bind_method(D_METHOD("make_spray_loop_wav", "seed", "rate", "seconds"),
			&WeatherNative::make_spray_loop_wav, DEFVAL(22050), DEFVAL(4.5));
	ClassDB::bind_method(D_METHOD("make_heavy_impact_wav", "seed", "variant", "rate", "seconds"),
			&WeatherNative::make_heavy_impact_wav, DEFVAL(0), DEFVAL(22050), DEFVAL(0.55));
	ClassDB::bind_method(D_METHOD("make_light_impact_wav", "seed", "variant", "rate", "seconds"),
			&WeatherNative::make_light_impact_wav, DEFVAL(0), DEFVAL(22050), DEFVAL(0.40));
	ClassDB::bind_method(D_METHOD("make_wind_layer_wav", "kind", "seconds", "rate", "seed"),
			&WeatherNative::make_wind_layer_wav, DEFVAL(13.0), DEFVAL(11025), DEFVAL(1));

	ClassDB::bind_method(D_METHOD("hash12", "x", "y"), &WeatherNative::hash12);
	ClassDB::bind_method(D_METHOD("vnoise", "x", "y"), &WeatherNative::vnoise);
	ClassDB::bind_method(D_METHOD("fbm3", "x", "y"), &WeatherNative::fbm3);
	ClassDB::bind_method(D_METHOD("puddle_depth_at", "x", "z", "puddle_amt", "puddle_scale", "hill_nrm_y"),
			&WeatherNative::puddle_depth_at, DEFVAL(1.0));
	ClassDB::bind_method(D_METHOD("puddle_depth_batch", "xz", "puddle_amt", "puddle_scale", "hill_nrm_y"),
			&WeatherNative::puddle_depth_batch, DEFVAL(PackedFloat32Array()));

	ClassDB::bind_method(D_METHOD("setup_puddle_ring", "capacity"),
			&WeatherNative::setup_puddle_ring, DEFVAL(1600));
	ClassDB::bind_method(D_METHOD("clear_puddle_ring"), &WeatherNative::clear_puddle_ring);
	ClassDB::bind_method(D_METHOD("emit_puddle_particle", "pos", "vel", "size", "life", "kind", "weight", "clock"),
			&WeatherNative::emit_puddle_particle);
	ClassDB::bind_method(D_METHOD("pack_puddle_splashes", "positions", "velocities", "sizes", "lives",
								 "kinds", "weights", "clock", "seeds"),
			&WeatherNative::pack_puddle_splashes, DEFVAL(PackedFloat32Array()));
	ClassDB::bind_method(D_METHOD("puddle_buffer"), &WeatherNative::puddle_buffer);
	ClassDB::bind_method(D_METHOD("puddle_head"), &WeatherNative::puddle_head);
	ClassDB::bind_method(D_METHOD("puddle_capacity"), &WeatherNative::puddle_capacity);
	ClassDB::bind_method(D_METHOD("puddle_count"), &WeatherNative::puddle_count);

	ClassDB::bind_method(D_METHOD("bolt_strength", "age", "phase"), &WeatherNative::bolt_strength);
	ClassDB::bind_method(D_METHOD("jagged_path", "a", "b", "levels", "jitter", "seed"),
			&WeatherNative::jagged_path, DEFVAL(5), DEFVAL(0.30), DEFVAL(1));
	ClassDB::bind_method(D_METHOD("build_bolt_paths", "ground", "seed", "detail", "jitter"),
			&WeatherNative::build_bolt_paths, DEFVAL(1), DEFVAL(5), DEFVAL(0.30));
	ClassDB::bind_method(D_METHOD("build_bolt_mesh", "paths", "eye", "strength", "glow_width",
								 "core_width", "glow_color", "core_color"),
			&WeatherNative::build_bolt_mesh, DEFVAL(1.45), DEFVAL(0.20),
			DEFVAL(Color(0.32f, 0.62f, 1.0f, 1.0f)), DEFVAL(Color(0.88f, 0.95f, 1.0f, 1.0f)));
	ClassDB::bind_method(D_METHOD("build_bolts_mesh", "bolts_paths", "strengths", "eye", "glow_width",
								 "core_width", "glow_color", "core_color"),
			&WeatherNative::build_bolts_mesh, DEFVAL(1.45), DEFVAL(0.20),
			DEFVAL(Color(0.32f, 0.62f, 1.0f, 1.0f)), DEFVAL(Color(0.88f, 0.95f, 1.0f, 1.0f)));
}

void WeatherNative::set_seed(int64_t p_seed) {
	rng_state = (uint64_t)p_seed;
	if (rng_state == 0) {
		rng_state = 0x517CC1B727220A95ULL;
	}
}

float WeatherNative::next_randf() {
	uint64_t x = rng_state;
	x ^= x >> 12;
	x ^= x << 25;
	x ^= x >> 27;
	rng_state = x;
	return (float)((x * 0x2545F4914F6CDD1DULL) >> 40) * (1.0f / 16777216.0f);
}

PackedFloat32Array WeatherNative::synth_spray_loop(int64_t p_seed, int p_rate, double p_seconds) const {
	const int rate = std::clamp(p_rate, 1000, 192000);
	const double secs = clampd_(p_seconds, 0.01, 60.0);
	const int n = std::max(1, (int)(secs * (double)rate));

	LocalRng rng(p_seed);
	std::vector<float> shared((size_t)n);
	for (int i = 0; i < n; i++) {
		shared[(size_t)i] = rng.randf() * 2.0f - 1.0f;
	}
	std::vector<float> out_l;
	std::vector<float> out_r;
	spray_channel_dsp(n, rate, secs, rng, shared, out_l);
	spray_channel_dsp(n, rate, secs, rng, shared, out_r);

	double sum = 0.0;
	float peak = 0.0f;
	for (int i = 0; i < n; i++) {
		const float l = out_l[(size_t)i];
		const float r = out_r[(size_t)i];
		sum += (double)l * (double)l + (double)r * (double)r;
		peak = std::max(peak, std::max(std::fabs(l), std::fabs(r)));
	}
	const float rms = (float)std::sqrt(sum / (double)(2 * n));
	float k = SPRAY_TARGET_RMS / std::max(rms, 1e-9f);
	if (peak * k > MAX_PEAK && peak > 1e-9f) {
		k = MAX_PEAK / peak;
	}

	PackedFloat32Array out;
	out.resize((int64_t)n * 2);
	float *w = out.ptrw();
	for (int i = 0; i < n; i++) {
		w[i * 2 + 0] = clampf_(out_l[(size_t)i] * k, -1.0f, 1.0f);
		w[i * 2 + 1] = clampf_(out_r[(size_t)i] * k, -1.0f, 1.0f);
	}
	return out;
}

PackedFloat32Array WeatherNative::synth_heavy_impact(int64_t p_seed, int p_variant, int p_rate, double p_seconds) const {
	const int rate = std::clamp(p_rate, 1000, 192000);
	const double secs = clampd_(p_seconds, 0.05, 10.0);
	const int n = std::max(1, (int)(secs * (double)rate));

	LocalRng rng(p_seed);
	std::vector<float> buf((size_t)n, 0.0f);

	const float f0 = rng.randf_range(190.0f, 238.0f) - (float)p_variant * 8.0f;
	const float f1 = rng.randf_range(86.0f, 108.0f);
	float thump_phase = 0.0f;
	const float hp_thump = std::exp(-TAU_F * 85.0f / (float)rate);
	const float lp_thump = std::exp(-TAU_F * 240.0f / (float)rate);
	float th_hp = 0.0f, th_lp1 = 0.0f, th_lp2 = 0.0f;

	const float hp_splash = std::exp(-TAU_F * 380.0f / (float)rate);
	const float lp_splash = std::exp(-TAU_F * 5200.0f / (float)rate);
	float sp_hp1 = 0.0f, sp_hp2 = 0.0f, sp_lp1 = 0.0f, sp_lp2 = 0.0f;
	const float slosh_hz = rng.randf_range(14.0f, 21.0f);
	const float slosh_ph = rng.randf_range(0.0f, TAU_F);

	const float tail_fade_start = (float)secs - 0.020f;
	for (int i = 0; i < n; i++) {
		const float t = (float)i / (float)rate;
		const float noise = rng.randf() * 2.0f - 1.0f;

		const float freq = f1 + (f0 - f1) * std::exp(-t / 0.032f);
		thump_phase += TAU_F * freq / (float)rate;
		const float thump_env = smoothstep_(0.0f, 0.004f, t) * std::exp(-t / 0.088f);
		th_hp = noise * (1.0f - hp_thump) + th_hp * hp_thump;
		const float th_n = noise - th_hp;
		th_lp1 = th_n * (1.0f - lp_thump) + th_lp1 * lp_thump;
		th_lp2 = th_lp1 * (1.0f - lp_thump) + th_lp2 * lp_thump;
		const float thump = (std::sin(thump_phase) * 0.55f + th_lp2 * 1.9f) * thump_env;

		sp_hp1 = noise * (1.0f - hp_splash) + sp_hp1 * hp_splash;
		const float sh1 = noise - sp_hp1;
		sp_hp2 = sh1 * (1.0f - hp_splash) + sp_hp2 * hp_splash;
		const float sh2 = sh1 - sp_hp2;
		sp_lp1 = sh2 * (1.0f - lp_splash) + sp_lp1 * lp_splash;
		sp_lp2 = sp_lp1 * (1.0f - lp_splash) + sp_lp2 * lp_splash;
		const float swell = (1.0f - std::exp(-t / 0.022f)) * std::exp(-t / 0.145f);
		const float slosh = 0.78f + 0.22f * std::sin(TAU_F * slosh_hz * t + slosh_ph);
		const float splash = sp_lp2 * swell * slosh * 1.55f;

		const float tail_env = 1.0f - smoothstep_(tail_fade_start, (float)secs, t);
		buf[(size_t)i] = (thump * 0.85f + splash) * tail_env;
	}

	const int drop_count = 8 + (std::abs(p_variant) % 3) * 2;
	for (int d = 0; d < drop_count; d++) {
		const float t0 = rng.randf_range(0.16f, 0.46f) + (float)d * 0.004f;
		if (t0 >= (float)secs - 0.03f) {
			continue;
		}
		const int start_idx = std::clamp((int)(t0 * (float)rate), 0, n - 1);
		const int drop_len = std::min(n - start_idx, (int)(0.034f * (float)rate));
		const float f_drop = rng.randf_range(950.0f, 2550.0f);
		const float amp = rng.randf_range(0.10f, 0.24f);
		const float tau_d = rng.randf_range(0.006f, 0.012f);
		float d_phase = 0.0f;
		for (int j = 0; j < drop_len; j++) {
			const float dt = (float)j / (float)rate;
			const float f_now = f_drop * (1.0f + 0.28f * (1.0f - std::exp(-dt / 0.008f)));
			d_phase += TAU_F * f_now / (float)rate;
			const float d_env = smoothstep_(0.0f, 0.0012f, dt) * std::exp(-dt / tau_d);
			const float tail_env = 1.0f - smoothstep_(tail_fade_start, (float)secs, t0 + dt);
			buf[(size_t)(start_idx + j)] += std::sin(d_phase) * amp * d_env * tail_env;
		}
	}

	float peak = 0.0f;
	for (int i = 0; i < n; i++) {
		peak = std::max(peak, std::fabs(buf[(size_t)i]));
	}
	float k = IMPACT_TARGET_PEAK / std::max(peak, 1e-9f);
	if (peak * k > MAX_PEAK && peak > 1e-9f) {
		k = MAX_PEAK / peak;
	}
	PackedFloat32Array out;
	out.resize(n);
	float *w = out.ptrw();
	for (int i = 0; i < n; i++) {
		w[i] = clampf_(buf[(size_t)i] * k, -1.0f, 1.0f);
	}
	return out;
}

PackedFloat32Array WeatherNative::synth_light_impact(int64_t p_seed, int p_variant, int p_rate, double p_seconds) const {
	const int rate = std::clamp(p_rate, 1000, 192000);
	const double secs = clampd_(p_seconds, 0.05, 10.0);
	const int n = std::max(1, (int)(secs * (double)rate));

	LocalRng rng(p_seed);
	std::vector<float> buf((size_t)n, 0.0f);

	const float slap_f0 = rng.randf_range(340.0f, 440.0f) + (float)p_variant * 15.0f;
	const float slap_f1 = rng.randf_range(160.0f, 210.0f);
	float slap_phase = 0.0f;
	const float hp_slap = std::exp(-TAU_F * 480.0f / (float)rate);
	const float lp_slap = std::exp(-TAU_F * 3600.0f / (float)rate);
	float sl_hp = 0.0f, sl_lp = 0.0f;

	const float hp_spray = std::exp(-TAU_F * 650.0f / (float)rate);
	const float lp_spray = std::exp(-TAU_F * 6200.0f / (float)rate);
	float sp_hp1 = 0.0f, sp_hp2 = 0.0f, sp_lp1 = 0.0f, sp_lp2 = 0.0f;
	const float mod_hz = rng.randf_range(24.0f, 34.0f);
	const float mod_ph = rng.randf_range(0.0f, TAU_F);

	const float tail_fade_start = (float)secs - 0.018f;
	for (int i = 0; i < n; i++) {
		const float t = (float)i / (float)rate;
		const float noise = rng.randf() * 2.0f - 1.0f;

		const float f_slap = slap_f1 + (slap_f0 - slap_f1) * std::exp(-t / 0.012f);
		slap_phase += TAU_F * f_slap / (float)rate;
		const float slap_env = smoothstep_(0.0f, 0.0015f, t) * std::exp(-t / 0.028f);
		sl_hp = noise * (1.0f - hp_slap) + sl_hp * hp_slap;
		sl_lp = (noise - sl_hp) * (1.0f - lp_slap) + sl_lp * lp_slap;
		const float slap = (std::sin(slap_phase) * 0.42f + sl_lp * 1.4f) * slap_env;

		sp_hp1 = noise * (1.0f - hp_spray) + sp_hp1 * hp_spray;
		const float sh1 = noise - sp_hp1;
		sp_hp2 = sh1 * (1.0f - hp_spray) + sp_hp2 * hp_spray;
		const float sh2 = sh1 - sp_hp2;
		sp_lp1 = sh2 * (1.0f - lp_spray) + sp_lp1 * lp_spray;
		sp_lp2 = sp_lp1 * (1.0f - lp_spray) + sp_lp2 * lp_spray;
		const float burst_env = smoothstep_(0.0f, 0.008f, t) * std::exp(-t / 0.095f);
		const float flutter = 0.80f + 0.20f * std::sin(TAU_F * mod_hz * t + mod_ph);
		const float spray = sp_lp2 * burst_env * flutter * 1.45f;

		const float tail_env = 1.0f - smoothstep_(tail_fade_start, (float)secs, t);
		buf[(size_t)i] = (slap * 0.90f + spray) * tail_env;
	}

	const int drop_count = 4 + (std::abs(p_variant) % 2) * 2;
	for (int d = 0; d < drop_count; d++) {
		const float t0 = rng.randf_range(0.12f, 0.33f) + (float)d * 0.004f;
		if (t0 >= (float)secs - 0.025f) {
			continue;
		}
		const int start_idx = std::clamp((int)(t0 * (float)rate), 0, n - 1);
		const int drop_len = std::min(n - start_idx, (int)(0.024f * (float)rate));
		const float f_drop = rng.randf_range(1400.0f, 3200.0f);
		const float amp = rng.randf_range(0.07f, 0.16f);
		const float tau_d = rng.randf_range(0.004f, 0.008f);
		float d_phase = 0.0f;
		for (int j = 0; j < drop_len; j++) {
			const float dt = (float)j / (float)rate;
			const float f_now = f_drop * (1.0f + 0.25f * (1.0f - std::exp(-dt / 0.006f)));
			d_phase += TAU_F * f_now / (float)rate;
			const float d_env = smoothstep_(0.0f, 0.001f, dt) * std::exp(-dt / tau_d);
			const float tail_env = 1.0f - smoothstep_(tail_fade_start, (float)secs, t0 + dt);
			buf[(size_t)(start_idx + j)] += std::sin(d_phase) * amp * d_env * tail_env;
		}
	}

	float peak = 0.0f;
	for (int i = 0; i < n; i++) {
		peak = std::max(peak, std::fabs(buf[(size_t)i]));
	}
	float k = IMPACT_TARGET_PEAK / std::max(peak, 1e-9f);
	if (peak * k > MAX_PEAK && peak > 1e-9f) {
		k = MAX_PEAK / peak;
	}
	PackedFloat32Array out;
	out.resize(n);
	float *w = out.ptrw();
	for (int i = 0; i < n; i++) {
		w[i] = clampf_(buf[(size_t)i] * k, -1.0f, 1.0f);
	}
	return out;
}

PackedFloat32Array WeatherNative::synth_wind_layer(int p_kind, double p_seconds, int p_rate, int64_t p_seed) const {
	const int rate = std::clamp(p_rate, 1000, 192000);
	const double secs = clampd_(p_seconds, 0.01, 60.0);
	const int n = std::max(1, (int)(secs * (double)rate));

	LocalRng rng(p_seed);
	std::vector<float> shared((size_t)n);
	for (int i = 0; i < n; i++) {
		shared[(size_t)i] = rng.randf() * 2.0f - 1.0f;
	}
	std::vector<float> out_l;
	std::vector<float> out_r;
	wind_channel_dsp(p_kind, n, rate, rng, shared, out_l);
	wind_channel_dsp(p_kind, n, rate, rng, shared, out_r);

	double sum = 0.0;
	float peak = 0.0f;
	for (int i = 0; i < n; i++) {
		const float l = out_l[(size_t)i];
		const float r = out_r[(size_t)i];
		sum += (double)l * (double)l + (double)r * (double)r;
		peak = std::max(peak, std::max(std::fabs(l), std::fabs(r)));
	}
	const float rms = (float)std::sqrt(sum / (double)(2 * n));
	float k = WIND_TARGET_RMS / std::max(rms, 1e-9f);
	if (peak * k > 0.97f && peak > 1e-9f) {
		k = 0.97f / peak;
	}

	PackedFloat32Array out;
	out.resize((int64_t)n * 2);
	float *w = out.ptrw();
	for (int i = 0; i < n; i++) {
		w[i * 2 + 0] = clampf_(out_l[(size_t)i] * k, -1.0f, 1.0f);
		w[i * 2 + 1] = clampf_(out_r[(size_t)i] * k, -1.0f, 1.0f);
	}
	return out;
}

PackedByteArray WeatherNative::float_to_pcm16(const PackedFloat32Array &p_samples) const {
	const int64_t n = p_samples.size();
	PackedByteArray data;
	data.resize(n * 2);
	if (n <= 0) {
		return data;
	}
	const float *r = p_samples.ptr();
	uint8_t *w = data.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const float clamped = clampf_(r[i], -1.0f, 1.0f);
		const int16_t s = (int16_t)(clamped * 32767.0f);
		w[i * 2 + 0] = (uint8_t)((uint16_t)s & 0xffU);
		w[i * 2 + 1] = (uint8_t)(((uint16_t)s >> 8) & 0xffU);
	}
	return data;
}

Ref<AudioStreamWAV> WeatherNative::make_wav(const PackedFloat32Array &p_samples, int p_rate, bool p_stereo,
		bool p_loop) const {
	const int rate = std::clamp(p_rate, 1000, 192000);
	const int channels = p_stereo ? 2 : 1;
	const int64_t frames = p_samples.size() / channels;
	PackedFloat32Array trimmed = p_samples;
	if (trimmed.size() != frames * channels) {
		trimmed.resize(frames * channels);
	}

	Ref<AudioStreamWAV> w;
	w.instantiate();
	w->set_format(AudioStreamWAV::FORMAT_16_BITS);
	w->set_stereo(p_stereo);
	w->set_mix_rate(rate);
	w->set_data(float_to_pcm16(trimmed));
	if (p_loop && frames > 0) {
		w->set_loop_mode(AudioStreamWAV::LOOP_FORWARD);
		w->set_loop_begin(0);
		w->set_loop_end((int32_t)frames);
	} else {
		w->set_loop_mode(AudioStreamWAV::LOOP_DISABLED);
	}
	return w;
}

Ref<AudioStreamWAV> WeatherNative::make_spray_loop_wav(int64_t p_seed, int p_rate, double p_seconds) const {
	return make_wav(synth_spray_loop(p_seed, p_rate, p_seconds), p_rate, true, true);
}

Ref<AudioStreamWAV> WeatherNative::make_heavy_impact_wav(int64_t p_seed, int p_variant, int p_rate,
		double p_seconds) const {
	return make_wav(synth_heavy_impact(p_seed, p_variant, p_rate, p_seconds), p_rate, false, false);
}

Ref<AudioStreamWAV> WeatherNative::make_light_impact_wav(int64_t p_seed, int p_variant, int p_rate,
		double p_seconds) const {
	return make_wav(synth_light_impact(p_seed, p_variant, p_rate, p_seconds), p_rate, false, false);
}

Ref<AudioStreamWAV> WeatherNative::make_wind_layer_wav(int p_kind, double p_seconds, int p_rate,
		int64_t p_seed) const {
	return make_wav(synth_wind_layer(p_kind, p_seconds, p_rate, p_seed), p_rate, true, true);
}

// --- FBM puddle depth & MultiMesh buffer packing ---

double WeatherNative::hash12(double p_x, double p_y) const {
	const double px = fposmodd_((double)(float)p_x, 4096.0);
	const double py = fposmodd_((double)(float)p_y, 4096.0);
	Vector3 p3((float)fractd_(px * 0.1031), (float)fractd_(py * 0.1031), (float)fractd_(px * 0.1031));
	const double d = (double)p3.x * ((double)p3.y + 33.33) + (double)p3.y * ((double)p3.z + 33.33) + (double)p3.z * ((double)p3.x + 33.33);
	p3 += Vector3((float)d, (float)d, (float)d);
	return fractd_(((double)p3.x + (double)p3.y) * (double)p3.z);
}

double WeatherNative::vnoise(double p_x, double p_y) const {
	const Vector2 x((float)p_x, (float)p_y);
	const Vector2 i(std::floor(x.x), std::floor(x.y));
	const Vector2 f(x.x - i.x, x.y - i.y);
	const double ux = (double)f.x * (double)f.x * (3.0 - 2.0 * (double)f.x);
	const double uy = (double)f.y * (double)f.y * (3.0 - 2.0 * (double)f.y);
	const double a = hash12((double)i.x, (double)i.y);
	const double b = hash12((double)i.x + 1.0, (double)i.y);
	const double c = hash12((double)i.x, (double)i.y + 1.0);
	const double d = hash12((double)i.x + 1.0, (double)i.y + 1.0);
	const double k1 = b - a;
	const double k2 = c - a;
	const double k4 = a - b - c + d;
	return a + k1 * ux + k2 * uy + k4 * ux * uy;
}

double WeatherNative::fbm3(double p_x, double p_y) const {
	Vector2 q((float)p_x, (float)p_y);
	double v = 0.5 * vnoise((double)q.x, (double)q.y);
	q = Vector2((float)(0.8 * (double)q.x - 0.6 * (double)q.y), (float)(0.6 * (double)q.x + 0.8 * (double)q.y)) * 2.03f;
	v += 0.3 * vnoise((double)q.x, (double)q.y);
	q = Vector2((float)(0.8 * (double)q.x - 0.6 * (double)q.y), (float)(0.6 * (double)q.x + 0.8 * (double)q.y)) * 2.01f;
	v += 0.2 * vnoise((double)q.x, (double)q.y);
	return v;
}

double WeatherNative::puddle_depth_at(double p_x, double p_z, double p_puddle_amt, double p_puddle_scale,
		double p_hill_nrm_y) const {
	const double amt = clampd_(p_puddle_amt, 0.0, 1.0);
	if (amt <= 0.001) {
		return 0.0;
	}
	const double flat_mask = smoothstepd_(0.92, 0.985, p_hill_nrm_y);
	if (flat_mask <= 0.001) {
		return 0.0;
	}
	const double sc = std::max(p_puddle_scale, 0.02);
	const Vector2 wxz((float)p_x, (float)p_z);
	const Vector2 p_base = wxz * (float)sc + Vector2(3.7f, 11.3f);
	const Vector2 p_det = wxz * (float)sc * 2.9f + Vector2(17.1f, -9.4f);
	const double base = fbm3((double)p_base.x, (double)p_base.y);
	const double detail = (vnoise((double)p_det.x, (double)p_det.y) - 0.5) * 0.14;
	const double n = base + detail + 0.05;
	const double thresh = lerpd_(0.73, 0.51, amt);
	const double cov = smoothstepd_(thresh, thresh + 0.045, n);
	return cov * flat_mask * smoothstepd_(0.0, 0.08, amt);
}

PackedFloat32Array WeatherNative::puddle_depth_batch(const PackedVector2Array &p_xz, double p_puddle_amt,
		double p_puddle_scale, const PackedFloat32Array &p_hill_nrm_y) const {
	const int64_t n = p_xz.size();
	PackedFloat32Array out;
	out.resize(n);
	if (n <= 0) {
		return out;
	}
	const Vector2 *xz_ptr = p_xz.ptr();
	const bool has_nrm = (p_hill_nrm_y.size() >= n);
	const float *nrm_ptr = has_nrm ? p_hill_nrm_y.ptr() : nullptr;
	float *w = out.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const double ny = has_nrm ? (double)nrm_ptr[i] : 1.0;
		w[i] = (float)puddle_depth_at(xz_ptr[i].x, xz_ptr[i].y, p_puddle_amt, p_puddle_scale, ny);
	}
	return out;
}

void WeatherNative::setup_puddle_ring(int p_capacity) {
	puddle_cap = std::max(1, p_capacity);
	puddle_write_head = 0;
	puddle_written = 0;
	puddle_buf.resize((int64_t)puddle_cap * PUDDLE_STRIDE);
	clear_puddle_ring();
}

void WeatherNative::clear_puddle_ring() {
	puddle_write_head = 0;
	puddle_written = 0;
	if (puddle_cap <= 0) {
		return;
	}
	if (puddle_buf.size() != (int64_t)puddle_cap * PUDDLE_STRIDE) {
		puddle_buf.resize((int64_t)puddle_cap * PUDDLE_STRIDE);
	}
	float *w = puddle_buf.ptrw();
	for (int i = 0; i < puddle_cap; i++) {
		float *dst = w + i * PUDDLE_STRIDE;
		std::memset(dst, 0, PUDDLE_STRIDE * sizeof(float));
		dst[0] = 1.0f;
		dst[5] = 1.0f;
		dst[10] = 1.0f;
		dst[12] = 0.5f;
		dst[13] = 0.5f;
		dst[14] = 0.5f;
		dst[15] = 0.0f;
	}
}

int WeatherNative::emit_puddle_particle(const Vector3 &p_pos, const Vector3 &p_vel, double p_size, double p_life,
		int p_kind, double p_weight, double p_clock) {
	if (puddle_cap <= 0) {
		setup_puddle_ring(1600);
	}
	const int slot = puddle_write_head;
	puddle_write_head = (puddle_write_head + 1) % puddle_cap;
	if (puddle_written < puddle_cap) {
		puddle_written += 1;
	}
	float *dst = puddle_buf.ptrw() + (int64_t)slot * PUDDLE_STRIDE;
	write_puddle_slot(dst, p_pos, p_vel, (float)p_size, (float)p_life, p_kind, (float)p_weight,
			(float)p_clock, next_randf() * 0.999f);
	return slot;
}

PackedFloat32Array WeatherNative::pack_puddle_splashes(const PackedVector3Array &p_positions,
		const PackedVector3Array &p_velocities, const PackedFloat32Array &p_sizes,
		const PackedFloat32Array &p_lives, const PackedInt32Array &p_kinds,
		const PackedFloat32Array &p_weights, double p_clock, const PackedFloat32Array &p_seeds) const {
	const int n = std::min({ (int)p_positions.size(), (int)p_velocities.size(), (int)p_sizes.size(),
			(int)p_lives.size(), (int)p_kinds.size(), (int)p_weights.size() });
	PackedFloat32Array out;
	if (n <= 0) {
		return out;
	}
	out.resize((int64_t)n * PUDDLE_STRIDE);
	const Vector3 *pos_p = p_positions.ptr();
	const Vector3 *vel_p = p_velocities.ptr();
	const float *sz_p = p_sizes.ptr();
	const float *lf_p = p_lives.ptr();
	const int32_t *kd_p = p_kinds.ptr();
	const float *wt_p = p_weights.ptr();
	const bool has_seeds = (int)p_seeds.size() >= n;
	const float *sd_p = has_seeds ? p_seeds.ptr() : nullptr;

	float *w = out.ptrw();
	for (int i = 0; i < n; i++) {
		const float sd = has_seeds ? clampf_(sd_p[i], 0.0f, 0.999f) : 0.5f;
		write_puddle_slot(w + (int64_t)i * PUDDLE_STRIDE, pos_p[i], vel_p[i], sz_p[i], lf_p[i],
				kd_p[i], wt_p[i], (float)p_clock, sd);
	}
	return out;
}

// --- Jagged lightning bolt paths & mesh generation ---

double WeatherNative::bolt_strength(double p_age, double p_phase) const {
	const float age = (float)p_age;
	if (age < 0.0f || age >= BOLT_LIFE) {
		return 0.0;
	}
	const float phase = (float)p_phase;
	const float t = age / BOLT_LIFE;
	const float flicker = 0.55f + 0.45f * std::sin(age * 72.0f + phase) * std::sin(age * 31.0f + phase * 2.0f);
	return (double)clampf_((1.0f - t * t) * flicker, 0.0f, 1.0f);
}

static PackedVector3Array jagged_with_rng(const Vector3 &p_a, const Vector3 &p_b, int p_levels,
		float p_jitter, LocalRng &r_rng) {
	const int levels = std::clamp(p_levels, 0, 10);
	std::vector<Vector3> pts;
	pts.reserve((size_t)(1 << levels) + 1);
	pts.push_back(p_a);
	pts.push_back(p_b);

	std::vector<Vector3> next;
	for (int level = 0; level < levels; level++) {
		next.clear();
		next.reserve(pts.size() * 2);
		for (size_t i = 0; i + 1 < pts.size(); i++) {
			const Vector3 &p = pts[i];
			const Vector3 &q = pts[i + 1];
			const float reach = p.distance_to(q) * p_jitter;
			next.push_back(p);
			next.push_back((p + q) * 0.5f + Vector3(
					r_rng.randf_range(-reach, reach),
					r_rng.randf_range(-reach, reach) * 0.28f,
					r_rng.randf_range(-reach, reach)));
		}
		next.push_back(pts.back());
		pts.swap(next);
	}

	PackedVector3Array out;
	out.resize((int64_t)pts.size());
	if (!pts.empty()) {
		std::memcpy(out.ptrw(), pts.data(), pts.size() * sizeof(Vector3));
	}
	return out;
}

PackedVector3Array WeatherNative::jagged_path(const Vector3 &p_a, const Vector3 &p_b, int p_levels,
		double p_jitter, int64_t p_seed) const {
	LocalRng rng(p_seed);
	return jagged_with_rng(p_a, p_b, p_levels, (float)p_jitter, rng);
}

Array WeatherNative::build_bolt_paths(const Vector3 &p_ground, int64_t p_seed, int p_detail,
		double p_jitter) const {
	const int detail = std::clamp(p_detail, 2, 10);
	const float jitter = (float)p_jitter;
	LocalRng rng(p_seed);

	const float h = rng.randf_range(BOLT_HEIGHT_MIN, BOLT_HEIGHT_MAX);
	const Vector3 top = p_ground + Vector3(rng.randf_range(-8.0f, 8.0f), h, rng.randf_range(-6.0f, 6.0f));
	const PackedVector3Array main_path = jagged_with_rng(top, p_ground, detail, jitter, rng);

	Array paths;
	paths.push_back(main_path);

	const int main_n = (int)main_path.size();
	const int forks_n = rng.randi_range(2, 4);
	const int lo_idx = std::max(1, (int)((float)main_n * 0.18f));
	const int hi_idx = std::max(lo_idx, (int)((float)main_n * 0.62f));

	for (int f = 0; f < forks_n; f++) {
		const int from_idx = std::min(rng.randi_range(lo_idx, hi_idx), main_n - 1);
		const Vector3 start = main_path[from_idx];
		const float left_h = std::max(start.y - p_ground.y, 12.0f);
		Vector3 dir(rng.randf_range(-1.0f, 1.0f), -1.25f, rng.randf_range(-1.0f, 1.0f));
		if (dir.length_squared() < 1e-8f) {
			dir = Vector3(0.0f, -1.0f, 0.0f);
		} else {
			dir = dir.normalized();
		}
		const Vector3 end_pt = start + dir * (left_h * BOLT_FORK_LENGTH * rng.randf_range(0.65f, 1.35f));
		paths.push_back(jagged_with_rng(start, end_pt, std::max(0, detail - 2), jitter, rng));
	}
	return paths;
}

Array WeatherNative::build_bolt_mesh(const Array &p_paths, const Vector3 &p_eye, double p_strength,
		double p_glow_width, double p_core_width, const Color &p_glow_color, const Color &p_core_color) const {
	std::vector<Vector3> verts;
	std::vector<Vector2> uvs;
	std::vector<Color> colors;
	std::vector<int32_t> indices;

	append_bolt_to_buffers(p_paths, p_eye, (float)p_strength, (float)p_glow_width, (float)p_core_width,
			p_glow_color, p_core_color, verts, uvs, colors, indices);
	return finalize_mesh_arrays(verts, uvs, colors, indices);
}

Array WeatherNative::build_bolts_mesh(const Array &p_bolts_paths, const PackedFloat32Array &p_strengths,
		const Vector3 &p_eye, double p_glow_width, double p_core_width,
		const Color &p_glow_color, const Color &p_core_color) const {
	const int n = std::min((int)p_bolts_paths.size(), (int)p_strengths.size());
	if (n <= 0) {
		return Array();
	}
	std::vector<Vector3> verts;
	std::vector<Vector2> uvs;
	std::vector<Color> colors;
	std::vector<int32_t> indices;
	const float *str_p = p_strengths.ptr();

	for (int i = 0; i < n; i++) {
		const Variant &bv = p_bolts_paths[i];
		if (bv.get_type() != Variant::ARRAY) {
			continue;
		}
		append_bolt_to_buffers((Array)bv, p_eye, str_p[i], (float)p_glow_width, (float)p_core_width,
				p_glow_color, p_core_color, verts, uvs, colors, indices);
	}
	return finalize_mesh_arrays(verts, uvs, colors, indices);
}
