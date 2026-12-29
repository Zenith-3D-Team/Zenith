// SPDX-License-Identifier: GPL-3.0-or-later
#include "movers_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <utility>

using namespace godot;

namespace {
constexpr double PI_D = 3.14159265358979323846;
constexpr double TAU_D = 6.28318530717958647692;
constexpr double TURN_RATE = 15.0;
constexpr int F_ODD = 1;
constexpr int F_HIDDEN = 2;
constexpr int F_BUILDER = 4;
constexpr int F_CARGO = 8;
constexpr int F_ANIMATED = 16;
constexpr int F_SIMULATED = 32;
constexpr int F_SIM_WORKING = 64;
constexpr int F_SIM_ORBIT = 128;
constexpr int F_SIM_NEXT_CARGO = 256;

constexpr int MV_HISTORY = 8;
constexpr int MV_HISTORY_MAX = 48;
constexpr int MV_NO_ORIENTATION = -1;

inline double move_toward_d(double from, double to, double delta) {
	return std::fabs(to - from) <= delta ? to : from + (to > from ? 1.0 : (to < from ? -1.0 : 0.0)) * delta;
}

inline double wrapf_d(double x, double mn, double mx) {
	double range = mx - mn;
	if (std::fabs(range) < 1e-5) {
		return mn;
	}
	double r = x - range * std::floor((x - mn) / range);
	if (r == mx) {
		r = mn;
	}
	return r;
}

// Godot's Math::is_equal_approx / wrapf (doubles), as GDScript's wrapf works.
inline bool equal_approx_d(double a, double b) {
	if (a == b) {
		return true;
	}
	double tol = 0.00001 * std::fabs(a);
	if (tol < 0.00001) {
		tol = 0.00001;
	}
	return std::fabs(a - b) < tol;
}

inline double wrapf_g(double value, double mn, double mx) {
	double range = mx - mn;
	if (std::fabs(range) < 0.00001) {
		return mn;
	}
	double result = value - (range * std::floor((value - mn) / range));
	if (equal_approx_d(result, mx)) {
		return mn;
	}
	return result;
}

inline double fposmod_d(double x, double y) {
	double r = std::fmod(x, y);
	if ((r < 0.0 && y > 0.0) || (r > 0.0 && y < 0.0)) {
		r += y;
	}
	return r == y ? 0.0 : r;
}

inline int posmod_i(int x, int m) {
	int r = x % m;
	return r < 0 ? r + m : r;
}

inline double lerp_d(double a, double b, double f) { return a + (b - a) * f; }

inline double angle_diff_d(double from, double to) {
	double diff = std::fmod(to - from, TAU_D);
	return std::fmod(2.0 * diff, TAU_D) - diff;
}

inline double lerp_angle_d(double from, double to, double weight) {
	return from + angle_diff_d(from, to) * weight;
}

inline double smoothstep_d(double edge0, double edge1, double x) {
	double t = std::clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0);
	return t * t * (3.0 - 2.0 * t);
}

inline double base_of(int parity, int k) {
	int match_k = (posmod_i(k, 2) == parity) ? k : (k - 1);
	return (double)match_k * MoversNative::EPOCH;
}

inline int epoch_of(double t) {
	return (int)std::floor(t / MoversNative::EPOCH);
}

inline double to_f32_d(double v) {
	return (double)(float)v;
}

inline std::string to_std_string(const String &s) {
	CharString cs = s.utf8();
	return std::string(cs.get_data(), (size_t)cs.length());
}

inline void write_buf_xform(float *dst, const Transform3D &t) {
	const Basis &b = t.basis;
	const Vector3 &o = t.origin;
	dst[0] = b.rows[0].x;
	dst[1] = b.rows[0].y;
	dst[2] = b.rows[0].z;
	dst[3] = o.x;
	dst[4] = b.rows[1].x;
	dst[5] = b.rows[1].y;
	dst[6] = b.rows[1].z;
	dst[7] = o.y;
	dst[8] = b.rows[2].x;
	dst[9] = b.rows[2].y;
	dst[10] = b.rows[2].z;
	dst[11] = o.z;
}

inline uint32_t xorshift32(uint32_t &s) {
	if (s == 0) {
		s = 2463534242u;
	}
	s ^= s << 13;
	s ^= s >> 17;
	s ^= s << 5;
	return s;
}

inline double rand_range_d(uint32_t &s, double lo, double hi) {
	double u = (double)(xorshift32(s) & 0x00FFFFFFu) / (double)0x01000000u;
	return lo + (hi - lo) * u;
}

// MoverRecords._lag_after
inline double lag_after(const float *d, double ticks) {
	double l0 = d[24];
	double g0 = d[25];
	double gg = d[26];
	double gap = move_toward_d(g0, gg, ticks * (gg > g0 ? (double)d[28] : 1.0));
	double want = std::max(2.0 * gap, (double)d[27] + gap);
	return want >= l0 ? std::min(l0 + 0.5 * ticks, want) : std::max(l0 - ticks, want);
}

// MoverRecords.write_xform
void xform(const float *d, double c_even, double c_odd, double inv_rate, float *out) {
	int flags = (int)d[12];
	double now = (flags & F_ODD) ? c_odd : c_even;
	double px, pz, yaw;
	if (flags & F_SIMULATED) {
		double since = std::max(now - d[15], 0.0) * inv_rate;
		if (flags & F_SIM_ORBIT) {
			double ang = (double)d[23] + std::max(now - d[8], 0.0) * d[22];
			px = d[2] + std::cos(ang) * d[21];
			pz = d[3] + std::sin(ang) * d[21];
			double sgn = d[22] >= 0.0f ? 1.0 : -1.0;
			double tang = std::atan2(std::sin(ang) * sgn, -std::cos(ang) * sgn);
			yaw = tang + wrapf_d(d[16] - tang, -PI_D, PI_D) * std::exp(-TURN_RATE * since);
		} else if (now < d[9] && d[9] > d[8] + 1e-4) {
			double f = std::clamp((now - d[8]) / ((double)d[9] - d[8]), 0.0, 1.0);
			px = lerp_d(d[0], d[2], f);
			pz = lerp_d(d[1], d[3], f);
			yaw = d[14] + wrapf_d((double)d[16] - d[14], -PI_D, PI_D) * std::exp(-TURN_RATE * since);
		} else if (d[10] > d[9] + 1e-4 && now < d[10]) {
			double f = std::clamp((now - d[9]) / ((double)d[10] - d[9]), 0.0, 1.0);
			px = lerp_d(d[2], d[4], f);
			pz = lerp_d(d[3], d[5], f);
			double since2 = std::max(now - std::max((double)d[15], (double)d[9]), 0.0) * inv_rate;
			yaw = d[17] + wrapf_d((double)d[14] - d[17], -PI_D, PI_D) * std::exp(-TURN_RATE * since2);
		} else {
			bool had_leg2 = d[10] > d[9] + 1e-4;
			if (had_leg2) {
				px = d[4];
				pz = d[5];
				double since2 = std::max(now - std::max((double)d[15], (double)d[9]), 0.0) * inv_rate;
				yaw = d[17] + wrapf_d((double)d[14] - d[17], -PI_D, PI_D) * std::exp(-TURN_RATE * since2);
			} else {
				px = d[2];
				pz = d[3];
				yaw = d[14] + wrapf_d((double)d[16] - d[14], -PI_D, PI_D) * std::exp(-TURN_RATE * since);
			}
		}
		double blend = std::exp(-(double)d[24] * since);
		px += d[6] * blend;
		pz += d[7] * blend;
	} else {
		double after = std::max(now - d[15], 0.0);
		double lag = lag_after(d, after);
		double drawn = now - lag;
		px = d[0];
		pz = d[1];
		if (drawn > d[8]) {
			bool found = false;
			for (int i = 0; i < 3; i++) {
				if (drawn <= d[9 + i]) {
					double span = (double)d[9 + i] - d[8 + i];
					double f = span > 1e-4 ? (drawn - d[8 + i]) / span : 1.0;
					px = lerp_d(d[i * 2], d[i * 2 + 2], f);
					pz = lerp_d(d[i * 2 + 1], d[i * 2 + 3], f);
					found = true;
					break;
				}
			}
			if (!found) {
				double span = (double)d[11] - d[10];
				if (span > 1e-4) {
					double f = std::min((drawn - d[10]) / span, (double)d[23]);
					px = lerp_d(d[4], d[6], f);
					pz = lerp_d(d[5], d[7], f);
				} else {
					px = d[6];
					pz = d[7];
				}
			}
		}
		double since3 = after * inv_rate;
		yaw = d[17] + wrapf_d((double)d[16] - d[17], -PI_D, PI_D) * std::exp(-TURN_RATE * since3);
	}
	double c = std::cos(yaw);
	double s = std::sin(yaw);
	out[0] = (float)c;
	out[1] = 0.0f;
	out[2] = (float)s;
	out[3] = (float)px;
	out[4] = 0.0f;
	out[5] = 1.0f;
	out[6] = 0.0f;
	out[7] = d[13];
	out[8] = (float)-s;
	out[9] = 0.0f;
	out[10] = (float)c;
	out[11] = (float)pz;
}

// MoverRecords.position
Vector3 position_of(const float *d, double c_even, double c_odd, double rate) {
	int flags = (int)d[12];
	double now = (flags & F_ODD) ? c_odd : c_even;
	if (flags & F_SIMULATED) {
		double r = std::max(rate, 1.0);
		double since = std::max(now - d[15], 0.0) / r;
		Vector2 at;
		if (flags & F_SIM_ORBIT) {
			double ang = (double)d[23] + std::max(now - d[8], 0.0) * d[22];
			at = Vector2(d[2], d[3]) + Vector2((float)std::cos(ang), (float)std::sin(ang)) * (float)d[21];
		} else if (now < d[9] && d[9] > d[8] + 1e-4) {
			double f = std::clamp((now - d[8]) / ((double)d[9] - d[8]), 0.0, 1.0);
			at = Vector2((float)lerp_d(d[0], d[2], f), (float)lerp_d(d[1], d[3], f));
		} else if (d[10] > d[9] + 1e-4 && now < d[10]) {
			double f = std::clamp((now - d[9]) / ((double)d[10] - d[9]), 0.0, 1.0);
			at = Vector2((float)lerp_d(d[2], d[4], f), (float)lerp_d(d[3], d[5], f));
		} else {
			bool had_leg2 = d[10] > d[9] + 1e-4;
			at = had_leg2 ? Vector2(d[4], d[5]) : Vector2(d[2], d[3]);
		}
		at += Vector2(d[6], d[7]) * (float)std::exp(-(double)d[24] * since);
		return Vector3(at.x, d[13], at.y);
	}
	double drawn = now - lag_after(d, std::max(now - d[15], 0.0));
	if (drawn <= d[8]) {
		return Vector3(d[0], d[13], d[1]);
	}
	for (int i = 0; i < 3; i++) {
		if (drawn <= d[9 + i]) {
			double span = (double)d[9 + i] - d[8 + i];
			double f = span > 1e-4 ? (drawn - d[8 + i]) / span : 1.0;
			return Vector3((float)lerp_d(d[i * 2], d[i * 2 + 2], f), d[13], (float)lerp_d(d[i * 2 + 1], d[i * 2 + 3], f));
		}
	}
	double span = (double)d[11] - d[10];
	if (span <= 1e-4) {
		return Vector3(d[6], d[13], d[7]);
	}
	double f = std::min((drawn - d[10]) / span, (double)d[23]);
	return Vector3((float)lerp_d(d[4], d[6], f), d[13], (float)lerp_d(d[5], d[7], f));
}

bool slot_active(const float *d, double c_even, double c_odd, double inv_rate) {
	int flags = (int)d[12];
	double now = (flags & F_ODD) ? c_odd : c_even;
	double after = std::max(now - d[15], 0.0);
	if (after < 2.0) {
		return true;
	}
	if (flags & F_SIMULATED) {
		if (flags & F_SIM_ORBIT) {
			return true;
		}
		if (now < std::max((double)d[9], (double)d[10])) {
			return true;
		}
		double since = after * inv_rate;
		if (std::fabs((double)d[6]) + std::fabs((double)d[7]) > 1e-4 && std::exp(-(double)d[24] * since) > 1e-4) {
			return true;
		}
		bool had_leg2 = d[10] > d[9] + 1e-4;
		double since_yaw = had_leg2 ? std::max(now - std::max((double)d[15], (double)d[9]), 0.0) * inv_rate : since;
		double yaw_from = had_leg2 ? d[14] : d[16];
		double yaw_to = had_leg2 ? d[17] : d[14];
		return std::fabs(wrapf_g(yaw_from - yaw_to, -PI_D, PI_D)) * std::exp(-TURN_RATE * since_yaw) > 1e-4;
	}
	double since3 = after * inv_rate;
	if (std::fabs(wrapf_g((double)d[16] - d[17], -PI_D, PI_D)) * std::exp(-TURN_RATE * since3) > 1e-4) {
		return true;
	}
	double drawn = now - lag_after(d, after);
	double span3 = (double)d[11] - d[10];
	double end_drawn = span3 > 1e-4 ? (double)d[10] + (double)d[23] * span3 : (double)d[11];
	return drawn < end_drawn;
}

double yaw_at_raw(const float *d, const double *tk, double rate, double t) {
	int flags = (int)d[12];
	double r = std::max(rate, 1.0);
	if (flags & F_SIMULATED) {
		double t_start = tk[0];
		double t_arr1 = tk[1];
		double t_arr2 = tk[2];
		double t_write = tk[4];
		double since = std::max(t - t_write, 0.0) / r;
		if (flags & F_SIM_ORBIT) {
			double ang = (double)d[23] + std::max(t - t_start, 0.0) * (double)d[22];
			double sgn = d[22] >= 0.0f ? 1.0 : -1.0;
			double tang_yaw = std::atan2(std::sin(ang) * sgn, -std::cos(ang) * sgn);
			return tang_yaw + wrapf_g((double)d[16] - tang_yaw, -PI_D, PI_D) * std::exp(-TURN_RATE * since);
		}
		if (t < t_arr1 && t_arr1 > t_start + 1e-4) {
			return (double)d[14] + wrapf_g((double)d[16] - (double)d[14], -PI_D, PI_D) * std::exp(-TURN_RATE * since);
		}
		if (t_arr2 > t_arr1 + 1e-4) {
			double since2 = std::max(t - std::max(t_write, t_arr1), 0.0) / r;
			return (double)d[17] + wrapf_g((double)d[14] - (double)d[17], -PI_D, PI_D) * std::exp(-TURN_RATE * since2);
		}
		return (double)d[14] + wrapf_g((double)d[16] - (double)d[14], -PI_D, PI_D) * std::exp(-TURN_RATE * since);
	}
	double since = std::max(t - tk[4], 0.0) / r;
	return (double)d[17] + wrapf_g((double)d[16] - (double)d[17], -PI_D, PI_D) * std::exp(-TURN_RATE * since);
}

Vector2 robot_carry_raw(const float *d, double c_even, double c_odd, double rate) {
	int flags = (int)d[12];
	if (!(flags & F_ANIMATED)) {
		return Vector2();
	}
	double now = to_f32_d((flags & F_ODD) ? c_odd : c_even);
	double r = std::max(rate, 1.0);
	if (flags & F_SIMULATED) {
		double since = std::max(now - (double)d[15], 0.0) / r;
		double grip_since = since;
		double carried_w = d[19];
		int out_flags = flags;
		double speed_tpt = 0.0;
		double still_ticks = 0.0;
		if (flags & F_SIM_ORBIT) {
			speed_tpt = std::fabs((double)d[21] * (double)d[22]);
		} else if (now < (double)d[9] && (double)d[9] > (double)d[8] + 1e-4) {
			speed_tpt = d[27];
		} else if ((double)d[10] > (double)d[9] + 1e-4 && now < (double)d[10]) {
			speed_tpt = d[27];
			bool has_c = (out_flags & F_CARGO) != 0;
			bool want_c = (flags & F_SIM_NEXT_CARGO) != 0;
			if (has_c != want_c) {
				carried_w = has_c ? 1.0 : 0.0;
				grip_since = std::max(now - std::max((double)d[15], (double)d[9]), 0.0) / r;
			}
			out_flags = want_c ? (out_flags | F_CARGO) : (out_flags & ~F_CARGO);
		} else {
			bool had_leg2 = (double)d[10] > (double)d[9] + 1e-4;
			still_ticks = std::max(now - std::max((double)d[9], (double)d[10]), 0.0) + (double)d[25];
			if (had_leg2) {
				bool has_c = (out_flags & F_CARGO) != 0;
				bool want_c = (flags & F_SIM_NEXT_CARGO) != 0;
				if (has_c != want_c) {
					carried_w = has_c ? 1.0 : 0.0;
					grip_since = std::max(now - std::max((double)d[15], (double)d[9]), 0.0) / r;
				}
				out_flags = want_c ? (out_flags | F_CARGO) : (out_flags & ~F_CARGO);
			}
		}
		double amount = move_toward_d((double)d[18], std::clamp(speed_tpt * r / MoversNative::ROBOT_FULL_SPEED, 0.0, 1.0), 3.0 * since);
		double stl = still_ticks / r;
		bool working = (out_flags & F_BUILDER) != 0 && (out_flags & F_SIM_WORKING) != 0 && stl > MoversNative::ROBOT_WORK_STILL;
		double reach = 0.0;
		if ((out_flags & F_BUILDER) == 0) {
			double want_grip = (out_flags & F_CARGO) != 0 ? 1.0 : 0.0;
			reach = move_toward_d(carried_w, want_grip, MoversNative::ROBOT_GRIP_RATE * grip_since);
		} else if (working) {
			double began = std::max(since - (stl - MoversNative::ROBOT_WORK_STILL), 0.0);
			reach = move_toward_d(move_toward_d(carried_w, 0.0, 3.0 * began), MoversNative::ROBOT_ARMS_REACH, 3.0 * (since - began));
		} else {
			reach = move_toward_d(carried_w, 0.0, 3.0 * since);
		}
		return Vector2((float)amount, (float)reach);
	}
	double after = std::max(now - (double)d[15], 0.0);
	double lag = lag_after(d, after);
	double drawn = now - lag;
	double pace = 1.0 - (lag - lag_after(d, std::max(after - 1.0, 0.0)));
	double speed = 0.0;
	double still = 0.0;
	if (drawn > (double)d[8]) {
		bool found = false;
		for (int i = 0; i < 3; i++) {
			if (drawn <= (double)d[9 + i]) {
				double span = (double)d[9 + i] - (double)d[8 + i];
				if (span > 1e-4) {
					double dx = (double)d[i * 2 + 2] - (double)d[i * 2];
					double dz = (double)d[i * 2 + 3] - (double)d[i * 2 + 1];
					speed = std::sqrt(dx * dx + dz * dz) / span;
				}
				found = true;
				break;
			}
		}
		if (!found) {
			double span = (double)d[11] - (double)d[10];
			double ext = d[23];
			if (span > 1e-4) {
				double f = (drawn - (double)d[10]) / span;
				if (f < ext) {
					double dx = (double)d[6] - (double)d[4];
					double dz = (double)d[7] - (double)d[5];
					speed = std::sqrt(dx * dx + dz * dz) / span;
				} else {
					still = drawn - ((double)d[10] + ext * span);
				}
			} else {
				still = drawn - (double)d[11];
			}
		}
	}
	double since = after / r;
	double amount = move_toward_d((double)d[18], std::clamp(speed * pace * r / MoversNative::ROBOT_FULL_SPEED, 0.0, 1.0), 3.0 * since);
	double stl = still / r;
	bool working = (flags & F_BUILDER) != 0 && stl > MoversNative::ROBOT_WORK_STILL;
	double reach = 0.0;
	if ((flags & F_BUILDER) == 0) {
		double want_grip = (flags & F_CARGO) != 0 ? 1.0 : 0.0;
		reach = move_toward_d((double)d[19], want_grip, MoversNative::ROBOT_GRIP_RATE * since);
	} else if (working) {
		double began = std::max(since - (stl - MoversNative::ROBOT_WORK_STILL), 0.0);
		reach = move_toward_d(move_toward_d((double)d[19], 0.0, 3.0 * began), MoversNative::ROBOT_ARMS_REACH, 3.0 * (since - began));
	} else {
		reach = move_toward_d((double)d[19], 0.0, 3.0 * since);
	}
	return Vector2((float)amount, (float)reach);
}

inline int64_t key_of(int64_t x, int64_t y) {
	return (x << 32) ^ (y & 0xffffffffLL);
}
inline int64_t floor_div(double v, double by) {
	return (int64_t)std::floor(v / by);
}

inline double variant_to_double(const Variant &v, double def = 0.0) {
	Variant::Type t = v.get_type();
	if (t == Variant::FLOAT) {
		return (double)v;
	}
	if (t == Variant::INT) {
		return (double)(int64_t)v;
	}
	return def;
}

inline int64_t variant_to_int64(const Variant &v, int64_t def = 0) {
	Variant::Type t = v.get_type();
	if (t == Variant::INT) {
		return (int64_t)v;
	}
	if (t == Variant::FLOAT) {
		return (int64_t)(double)v;
	}
	return def;
}
} // namespace

// ============================================================================
// Existing batch xform / query / rail methods
// ============================================================================

PackedVector3Array MoversNative::positions(const PackedFloat32Array &p_data, const PackedInt32Array &p_slots, int p_count,
		double p_c_even, double p_c_odd, double p_rate) {
	int n = std::min((int)p_slots.size(), p_count);
	PackedVector3Array out;
	if (n <= 0) {
		return out;
	}
	out.resize(n);
	Vector3 *o = out.ptrw();
	const float *data = p_data.ptr();
	const int64_t dsize = p_data.size();
	const int32_t *slots = p_slots.ptr();
	for (int i = 0; i < n; i++) {
		int slot = slots[i];
		if (slot < 0 || (int64_t)(slot + 1) * FLOATS > dsize) {
			o[i] = Vector3();
			continue;
		}
		o[i] = position_of(data + (int64_t)slot * FLOATS, p_c_even, p_c_odd, p_rate);
	}
	return out;
}

bool MoversNative::any_active(const PackedFloat32Array &p_data, const PackedInt32Array &p_slots, int p_count,
		double p_c_even, double p_c_odd, double p_inv_rate) {
	int n = std::min((int)p_slots.size(), p_count);
	const float *data = p_data.ptr();
	const int64_t dsize = p_data.size();
	const int32_t *slots = p_slots.ptr();
	for (int i = 0; i < n; i++) {
		int slot = slots[i];
		if (slot < 0) {
			continue;
		}
		int64_t o = (int64_t)slot * FLOATS;
		if (o + 28 >= dsize) {
			return true;
		}
		if (slot_active(data + o, p_c_even, p_c_odd, p_inv_rate)) {
			return true;
		}
	}
	return false;
}

void MoversNative::set_rail_params(double p_ramp_length, double p_elevation, double p_elevated_track, double p_cell, double p_chunk) {
	ramp_length = p_ramp_length;
	elevation = p_elevation;
	elevated_track = p_elevated_track;
	rail_cell = p_cell > 0.0 ? p_cell : 4.0;
	chunk_size = p_chunk > 0.0 ? p_chunk : 32.0;
}

void MoversNative::set_rail_chunk(const Vector2i &p_coord, const PackedInt32Array &p_cells, const PackedFloat64Array &p_entries) {
	RailChunk ch;
	const int32_t *cells = p_cells.ptr();
	const double *e = p_entries.ptr();
	const int64_t ne = p_entries.size() / 4;
	ch.entries.reserve((size_t)ne);
	for (int64_t i = 0; i < ne; i++) {
		RailEntry r;
		r.kind = (int)e[i * 4];
		r.at = Vector2((float)e[i * 4 + 1], (float)e[i * 4 + 2]);
		r.third = e[i * 4 + 3];
		ch.entries.push_back(r);
	}
	const int64_t nc = p_cells.size() / 4;
	for (int64_t i = 0; i < nc; i++) {
		int start = cells[i * 4 + 2];
		int count = cells[i * 4 + 3];
		if (start < 0 || count <= 0 || (int64_t)start + count > ne) {
			continue;
		}
		ch.cells[key_of(cells[i * 4], cells[i * 4 + 1])] = std::make_pair(start, count);
	}
	rail_chunks[key_of(p_coord.x, p_coord.y)] = std::move(ch);
}

void MoversNative::clear_rail_chunk(const Vector2i &p_coord) {
	rail_chunks.erase(key_of(p_coord.x, p_coord.y));
}

PackedInt32Array MoversNative::rail_chunks_for(const PackedVector2Array &p_points) const {
	PackedInt32Array out;
	std::unordered_map<int64_t, bool> seen;
	const float grow = (float)(ramp_length * 0.5 + 1.0);
	const float cs = (float)chunk_size;
	const Vector2 *pts = p_points.ptr();
	for (int64_t i = 0; i < p_points.size(); i++) {
		const Vector2 p = pts[i];
		int64_t cx = floor_div(p.x, chunk_size);
		int64_t cy = floor_div(p.y, chunk_size);
		for (int dy = -1; dy <= 1; dy++) {
			for (int dx = -1; dx <= 1; dx++) {
				int64_t x = cx + dx;
				int64_t y = cy + dy;
				if (dx != 0 || dy != 0) {
					float px = (float)(x * (int64_t)chunk_size) - grow;
					float py = (float)(y * (int64_t)chunk_size) - grow;
					float sz = cs + grow * 2.0f;
					if (p.x < px || p.y < py || p.x >= px + sz || p.y >= py + sz) {
						continue;
					}
				}
				int64_t k = key_of(x, y);
				if (seen.emplace(k, true).second) {
					out.push_back((int32_t)x);
					out.push_back((int32_t)y);
				}
			}
		}
	}
	return out;
}

double MoversNative::rail_height_of(const Vector2 &p_point, double p_was) const {
	bool ground = false;
	bool elevated = false;
	const int64_t cell = key_of(floor_div(p_point.x, rail_cell), floor_div(p_point.y, rail_cell));
	const int64_t cx = floor_div(p_point.x, chunk_size);
	const int64_t cy = floor_div(p_point.y, chunk_size);
	const float grow = (float)(ramp_length * 0.5 + 1.0);
	const float cs = (float)chunk_size;
	const double half = ramp_length * 0.5;
	for (int dy = -1; dy <= 1; dy++) {
		for (int dx = -1; dx <= 1; dx++) {
			int64_t x = cx + dx;
			int64_t y = cy + dy;
			auto it = rail_chunks.find(key_of(x, y));
			if (it == rail_chunks.end()) {
				continue;
			}
			if (dx != 0 || dy != 0) {
				float px = (float)(x * (int64_t)chunk_size) - grow;
				float py = (float)(y * (int64_t)chunk_size) - grow;
				float sz = cs + grow * 2.0f;
				if (p_point.x < px || p_point.y < py || p_point.x >= px + sz || p_point.y >= py + sz) {
					continue;
				}
			}
			const RailChunk &ch = it->second;
			auto ci = ch.cells.find(cell);
			if (ci == ch.cells.end()) {
				continue;
			}
			const int end = ci->second.first + ci->second.second;
			for (int k = ci->second.first; k < end; k++) {
				const RailEntry &e = ch.entries[(size_t)k];
				if (e.kind == 2) {
					double a = -(-(double)(int)e.third / 16.0 * TAU_D);
					Vector2 uphill((float)std::sin(a), (float)-std::cos(a));
					Vector2 d = p_point - e.at;
					float along = d.dot(uphill);
					if (std::fabs((double)along) <= half && std::fabs((double)d.dot(Vector2(-uphill.y, uphill.x))) < 1.0) {
						double t = std::clamp((double)along / ramp_length + 0.5, 0.0, 1.0);
						t = std::clamp((t - 0.04) / 0.8, 0.0, 1.0);
						return elevation * (0.4 * t + 0.6 * t * t * (3.0 - 2.0 * t));
					}
				} else if ((double)p_point.distance_squared_to(e.at) <= e.third) {
					if (e.kind == 1) {
						elevated = true;
					} else {
						ground = true;
					}
				}
			}
		}
	}
	if (elevated && (!ground || p_was > elevated_track * 0.5)) {
		return elevated_track;
	}
	if (ground) {
		return 0.0;
	}
	return p_was;
}

PackedFloat64Array MoversNative::rail_heights(const PackedVector2Array &p_points, const PackedFloat64Array &p_was) const {
	PackedFloat64Array out;
	const int64_t n = p_points.size();
	out.resize(n);
	double *o = out.ptrw();
	const Vector2 *pts = p_points.ptr();
	const double *was = p_was.ptr();
	const int64_t nw = p_was.size();
	for (int64_t i = 0; i < n; i++) {
		o[i] = rail_height_of(pts[i], i < nw ? was[i] : 0.0);
	}
	return out;
}

PackedFloat32Array MoversNative::write_xforms(const PackedFloat32Array &p_data, const PackedInt32Array &p_slots, int p_count,
		const PackedFloat32Array &p_buf, double p_c_even, double p_c_odd, double p_inv_rate, int p_mode) {
	int n = std::min((int)p_slots.size(), p_count);
	last_skipped = 0;
	PackedFloat32Array out = p_buf;
	if (n <= 0 || out.size() < n * STRIDE) {
		return out;
	}
	const float *data = p_data.ptr();
	const int64_t dsize = p_data.size();
	const int32_t *slots = p_slots.ptr();
	float *buf = out.ptrw();
	int skipped = 0;
	for (int i = 0; i < n; i++) {
		int slot = slots[i];
		if (slot < 0 || (int64_t)(slot + 1) * FLOATS > dsize) {
			skipped++;
			continue;
		}
		float *o = buf + (int64_t)i * STRIDE;
		xform(data + (int64_t)slot * FLOATS, p_c_even, p_c_odd, p_inv_rate, o);
		if (p_mode == 1) {
			o[12] = 0.0f;
			o[13] = 1.0f;
			o[14] = (float)(slot + 1);
			o[15] = 1.0f;
		} else {
			o[12] = (float)slot;
			o[13] = 1.0f;
		}
	}
	last_skipped = skipped;
	return out;
}

PackedFloat32Array MoversNative::xform_of(const PackedFloat32Array &p_data, int p_slot, double p_c_even, double p_c_odd, double p_inv_rate) {
	PackedFloat32Array out;
	out.resize(12);
	if (p_slot < 0 || (int64_t)(p_slot + 1) * FLOATS > p_data.size()) {
		return out;
	}
	xform(p_data.ptr() + (int64_t)p_slot * FLOATS, p_c_even, p_c_odd, p_inv_rate, out.ptrw());
	return out;
}

namespace {
inline int64_t gd_int_m(const Variant &v) {
	switch (v.get_type()) {
		case Variant::INT:
			return (int64_t)v;
		case Variant::FLOAT: {
			double d = (double)v;
			if (!std::isfinite(d) || d > 9.2e18 || d < -9.2e18) {
				return 0;
			}
			return (int64_t)d;
		}
		default:
			return 0;
	}
}
} // namespace

PackedInt64Array MoversNative::mv_unpack(const Array &p_list, bool p_deltas) {
	PackedInt64Array out;
	int64_t n = p_list.size();
	out.resize(n * 5);
	int64_t *op = out.ptrw();
	int64_t w = 0;
	int64_t unit = 0, proto = 0, x = 0, y = 0;
	for (int64_t i = 0; i < n; i++) {
		const Variant &rv = p_list[i];
		if (rv.get_type() != Variant::ARRAY) {
			continue;
		}
		Array r = rv;
		if (r.size() < 4) {
			continue;
		}
		int64_t a = gd_int_m(r[0]), b = gd_int_m(r[1]), c = gd_int_m(r[2]), d = gd_int_m(r[3]);
		if (p_deltas) {
			unit += a;
			proto += b;
			x += c;
			y += d;
		} else {
			unit = a;
			proto = b;
			x = c;
			y = d;
		}
		op[w++] = unit;
		op[w++] = proto;
		op[w++] = x;
		op[w++] = y;
		op[w++] = r.size() >= 5 ? gd_int_m(r[4]) : -1;
	}
	out.resize(w);
	return out;
}

PackedInt64Array MoversNative::rb_units(const Variant &p_list, int p_stride) {
	PackedInt64Array out;
	if (p_stride <= 0) {
		return out;
	}
	switch (p_list.get_type()) {
		case Variant::PACKED_INT32_ARRAY: {
			PackedInt32Array l = p_list;
			for (int64_t i = 0; i + p_stride <= l.size(); i += p_stride) {
				out.append(l[i]);
			}
		} break;
		case Variant::PACKED_INT64_ARRAY: {
			PackedInt64Array l = p_list;
			for (int64_t i = 0; i + p_stride <= l.size(); i += p_stride) {
				out.append(l[i]);
			}
		} break;
		case Variant::ARRAY: {
			Array l = p_list;
			for (int64_t i = 0; i + p_stride <= l.size(); i += p_stride) {
				out.append(gd_int_m(l[i]));
			}
		} break;
		default:
			break;
	}
	return out;
}

// ============================================================================
// MoverRecords C++ store
// ============================================================================

void MoversNative::rec_grow() {
	rec_rows = std::max(8, rec_rows * 2);
	rec_data.resize((size_t)rec_rows * ROW * 4, 0.0f);
	rec_ticks.resize((size_t)rec_rows * PER_ROW * 5, 0.0);
	rec_epochs.resize((size_t)rec_rows * PER_ROW, 0);
	rec_live.resize((size_t)rec_rows * PER_ROW, 0);
	rec_rows_changed = true;
	rec_dirty = true;
	rec_data_stale = true;
}

int MoversNative::rec_alloc() {
	int slot;
	if (!rec_free.empty()) {
		slot = rec_free.back();
		rec_free.pop_back();
	} else {
		slot = rec_used;
		rec_used++;
		if (rec_used > rec_rows * PER_ROW) {
			rec_grow();
		}
	}
	rec_live[(size_t)slot] = 1;
	rec_live_count++;
	rec_data[(size_t)slot * FLOATS + 12] = (float)F_HIDDEN;
	rec_dirty = true;
	rec_data_stale = true;
	return slot;
}

void MoversNative::rec_reserve(int p_n) {
	while (rec_used + p_n - (int)rec_free.size() > rec_rows * PER_ROW) {
		rec_grow();
	}
}

void MoversNative::rec_release(int p_slot) {
	if (p_slot < 0 || p_slot >= rec_used || rec_live[(size_t)p_slot] == 0) {
		return;
	}
	rec_live[(size_t)p_slot] = 0;
	rec_live_count--;
	rec_free.push_back(p_slot);
	size_t o = (size_t)p_slot * FLOATS + 12;
	rec_data[o] = (float)((int)rec_data[o] | F_HIDDEN);
	rec_dirty = true;
	rec_data_stale = true;
}

void MoversNative::rec_set_flag(int p_slot, int p_flag, bool p_on) {
	if (p_slot < 0 || (size_t)p_slot * FLOATS + 12 >= rec_data.size()) {
		return;
	}
	size_t o = (size_t)p_slot * FLOATS + 12;
	int was = (int)rec_data[o];
	int now = p_on ? (was | p_flag) : (was & ~p_flag);
	if (now != was) {
		rec_data[o] = (float)now;
		rec_dirty = true;
		rec_data_stale = true;
	}
}

void MoversNative::rec_set_epoch(int p_k) {
	rec_epoch = p_k;
	rec_migrate.clear();
	for (int slot = 0; slot < rec_used; slot++) {
		if (rec_live[(size_t)slot] != 0 && rec_epochs[(size_t)slot] != p_k) {
			rec_migrate.push_back(slot);
		}
	}
}

void MoversNative::rec_move_some() {
	auto t0 = std::chrono::steady_clock::now();
	int k = rec_epoch;
	int parity = posmod_i(k, 2);
	double base = base_of(parity, k);
	while (!rec_migrate.empty()) {
		auto elapsed = std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t0).count();
		if (elapsed >= MIGRATE_USEC) {
			break;
		}
		int slot = rec_migrate.back();
		rec_migrate.pop_back();
		if (rec_live[(size_t)slot] == 0 || rec_epochs[(size_t)slot] == k) {
			continue;
		}
		size_t o = (size_t)slot * FLOATS;
		size_t to = (size_t)slot * 5;
		for (int i = 0; i < 4; i++) {
			rec_data[o + 8 + i] = (float)(rec_ticks[to + i] - base);
		}
		rec_data[o + 15] = (float)(rec_ticks[to + 4] - base);
		rec_data[o + 12] = (float)(((int)rec_data[o + 12] & ~F_ODD) | (parity == 1 ? F_ODD : 0));
		rec_epochs[(size_t)slot] = k;
		rec_dirty = true;
		rec_data_stale = true;
	}
}

void MoversNative::rec_write_raw(int p_slot, const double *p_sx, const double *p_sz, const double *p_st, int p_npts,
		int p_flags, double p_height, double p_walked, double p_loop, double p_now, double p_lag0,
		double p_gap0, double p_gap_goal, double p_key_gap, double p_ease, double p_yaw0, double p_yaw_goal,
		double p_c0, double p_c1, double p_k0, double p_k1, double p_k2, double p_ext) {
	if (p_slot < 0 || (size_t)(p_slot + 1) * FLOATS > rec_data.size() || p_npts <= 0) {
		return;
	}
	int now_ep = epoch_of(p_now);
	if (std::abs(now_ep - rec_epoch) > 1) {
		rec_set_epoch(now_ep);
	}
	int k = rec_epoch;
	int parity = posmod_i(k, 2);
	double base = base_of(parity, k);
	size_t o = (size_t)p_slot * FLOATS;
	size_t to = (size_t)p_slot * 5;
	int first = std::max(0, p_npts - 4);
	double length = 0.0;
	double last_x = 0.0;
	double last_z = 0.0;
	for (int i = 0; i < 4; i++) {
		int j = std::max(first, p_npts - 4 + i);
		double px = p_sx[j];
		double pz = p_sz[j];
		double pt = p_st[j];
		rec_data[o + i * 2] = (float)px;
		rec_data[o + i * 2 + 1] = (float)pz;
		rec_data[o + 8 + i] = (float)(pt - base);
		rec_ticks[to + i] = pt;
		if (i > 0) {
			double dx = px - last_x;
			double dz = pz - last_z;
			length += std::sqrt(dx * dx + dz * dz);
		}
		last_x = px;
		last_z = pz;
	}
	double walked = p_walked - length;
	if (p_loop > 0.0) {
		walked = fposmod_d(walked, p_loop);
	}
	rec_data[o + 12] = (float)((p_flags & ~F_ODD) | (parity == 1 ? F_ODD : 0));
	rec_data[o + 13] = (float)p_height;
	rec_data[o + 14] = (float)walked;
	rec_data[o + 15] = (float)(p_now - base);
	rec_data[o + 16] = (float)p_yaw0;
	rec_data[o + 17] = (float)p_yaw_goal;
	rec_data[o + 18] = (float)p_c0;
	rec_data[o + 19] = (float)p_c1;
	rec_data[o + 20] = (float)p_k0;
	rec_data[o + 21] = (float)p_k1;
	rec_data[o + 22] = (float)p_k2;
	rec_data[o + 23] = (float)p_ext;
	rec_data[o + 24] = (float)p_lag0;
	rec_data[o + 25] = (float)p_gap0;
	rec_data[o + 26] = (float)p_gap_goal;
	rec_data[o + 27] = (float)p_key_gap;
	rec_data[o + 28] = (float)p_ease;
	rec_ticks[to + 4] = p_now;
	rec_epochs[(size_t)p_slot] = k;
	rec_dirty = true;
	rec_data_stale = true;
}

void MoversNative::rec_write(int p_slot, const Array &p_spots, const Array &p_ticks, int p_flags, double p_height,
		double p_walked, double p_loop, double p_now, double p_lag0, double p_gap0, double p_gap_goal,
		double p_key_gap, double p_ease, double p_yaw0, double p_yaw_goal, double p_c0, double p_c1,
		double p_k0, double p_k1, double p_k2, double p_ext) {
	int n = std::min((int)p_spots.size(), (int)p_ticks.size());
	if (n <= 0) {
		return;
	}
	int first = std::max(0, n - 4);
	double sx[4], sz[4], st[4];
	for (int i = 0; i < 4; i++) {
		int j = std::max(first, n - 4 + i);
		Vector3 p = p_spots[j];
		sx[i] = p.x;
		sz[i] = p.z;
		st[i] = (double)p_ticks[j];
	}
	rec_write_raw(p_slot, sx, sz, st, 4, p_flags, p_height, p_walked, p_loop, p_now, p_lag0,
			p_gap0, p_gap_goal, p_key_gap, p_ease, p_yaw0, p_yaw_goal, p_c0, p_c1, p_k0, p_k1, p_k2, p_ext);
}

void MoversNative::rec_write_sim(int p_slot, const Vector2 &p_start, const Vector2 &p_end1, const Vector2 &p_end2,
		const Vector2 &p_err, double p_t_start, double p_t_arr1, double p_t_arr2, int p_flags,
		double p_height, double p_now, double p_yaw0, double p_leg1_yaw, double p_leg2_yaw,
		double p_c0, double p_c1, double p_bob_phase, double p_orbit_radius, double p_orbit_rate,
		double p_orbit_phase, double p_blend_decay, double p_hover_still_ticks, double p_speed_tpt) {
	if (p_slot < 0 || (size_t)(p_slot + 1) * FLOATS > rec_data.size()) {
		return;
	}
	int now_ep = epoch_of(p_now);
	if (std::abs(now_ep - rec_epoch) > 1) {
		rec_set_epoch(now_ep);
	}
	int k = rec_epoch;
	int parity = posmod_i(k, 2);
	double base = base_of(parity, k);
	size_t o = (size_t)p_slot * FLOATS;
	size_t to = (size_t)p_slot * 5;
	rec_data[o + 0] = p_start.x;
	rec_data[o + 1] = p_start.y;
	rec_data[o + 2] = p_end1.x;
	rec_data[o + 3] = p_end1.y;
	rec_data[o + 4] = p_end2.x;
	rec_data[o + 5] = p_end2.y;
	rec_data[o + 6] = p_err.x;
	rec_data[o + 7] = p_err.y;
	rec_data[o + 8] = (float)(p_t_start - base);
	rec_data[o + 9] = (float)(p_t_arr1 - base);
	rec_data[o + 10] = (float)(p_t_arr2 - base);
	rec_data[o + 11] = (float)(p_t_arr2 - base);
	rec_data[o + 12] = (float)(((p_flags | F_SIMULATED) & ~F_ODD) | (parity == 1 ? F_ODD : 0));
	rec_data[o + 13] = (float)p_height;
	rec_data[o + 14] = (float)p_leg1_yaw;
	rec_data[o + 15] = (float)(p_now - base);
	rec_data[o + 16] = (float)p_yaw0;
	rec_data[o + 17] = (float)p_leg2_yaw;
	rec_data[o + 18] = (float)p_c0;
	rec_data[o + 19] = (float)p_c1;
	rec_data[o + 20] = (float)p_bob_phase;
	rec_data[o + 21] = (float)p_orbit_radius;
	rec_data[o + 22] = (float)p_orbit_rate;
	rec_data[o + 23] = (float)p_orbit_phase;
	rec_data[o + 24] = (float)p_blend_decay;
	rec_data[o + 25] = (float)p_hover_still_ticks;
	rec_data[o + 26] = 0.0f;
	rec_data[o + 27] = (float)p_speed_tpt;
	rec_data[o + 28] = 0.0f;
	rec_data[o + 29] = 0.0f;
	rec_data[o + 30] = 0.0f;
	rec_data[o + 31] = 0.0f;
	rec_ticks[to + 0] = p_t_start;
	rec_ticks[to + 1] = p_t_arr1;
	rec_ticks[to + 2] = p_t_arr2;
	rec_ticks[to + 3] = p_t_arr2;
	rec_ticks[to + 4] = p_now;
	rec_epochs[(size_t)p_slot] = k;
	rec_dirty = true;
	rec_data_stale = true;
}

int MoversNative::rec_frame(double p_clock_tick, double p_ticks_a_second, double p_delta) {
	rec_tick = p_clock_tick;
	rec_rate = p_ticks_a_second;
	rec_seconds = fposmod_d(rec_seconds + p_delta, IDLE_PERIOD);
	int k = epoch_of(std::max(rec_tick, 0.0));
	if (k != rec_epoch) {
		rec_set_epoch(k);
	}
	if (!rec_migrate.empty()) {
		rec_move_some();
	}
	int mask = 0;
	if (rec_live_count > 0) {
		mask |= 1;
	}
	if (rec_dirty) {
		mask |= 2;
	}
	if (rec_rows_changed) {
		mask |= 4;
	}
	return mask;
}

PackedByteArray MoversNative::rec_upload_bytes() {
	rec_dirty = false;
	rec_rows_changed = false;
	PackedByteArray out;
	if (rec_data.empty()) {
		return out;
	}
	size_t bytes = rec_data.size() * sizeof(float);
	out.resize((int64_t)bytes);
	std::memcpy(out.ptrw(), rec_data.data(), bytes);
	return out;
}

PackedFloat32Array MoversNative::rec_get_data() const {
	if (rec_data_stale) {
		rec_data_stale = false;
		rec_data_cache.resize((int64_t)rec_data.size());
		if (!rec_data.empty()) {
			std::memcpy(rec_data_cache.ptrw(), rec_data.data(), rec_data.size() * sizeof(float));
		}
	}
	return rec_data_cache;
}

void MoversNative::rec_set_data(const PackedFloat32Array &p_data) {
	rec_data_cache = p_data;
	rec_data_stale = false;
	size_t n = (size_t)p_data.size();
	rec_data.resize(n);
	if (n > 0) {
		std::memcpy(rec_data.data(), p_data.ptr(), n * sizeof(float));
	}
	rec_dirty = true;
}

Vector2 MoversNative::rec_clocks() const {
	return Vector2((float)(rec_tick - base_of(0, rec_epoch)), (float)(rec_tick - base_of(1, rec_epoch)));
}

double MoversNative::rec_last_tick(int p_slot) const {
	if (p_slot < 0 || (size_t)(p_slot + 1) * FLOATS > rec_data.size()) {
		return 0.0;
	}
	size_t o = (size_t)p_slot * FLOATS;
	size_t to = (size_t)p_slot * 5;
	if (((int)rec_data[o + 12] & F_SIMULATED) != 0) {
		double end_t = std::max(rec_ticks[to + 1], rec_ticks[to + 2]);
		return end_t - (double)rec_data[o + 25];
	}
	return rec_ticks[to + 3] + rec_lag_at(p_slot, rec_tick);
}

double MoversNative::rec_lag_at(int p_slot, double p_t) const {
	if (p_slot < 0 || (size_t)(p_slot + 1) * FLOATS > rec_data.size()) {
		return 0.0;
	}
	size_t o = (size_t)p_slot * FLOATS;
	size_t to = (size_t)p_slot * 5;
	return lag_after(rec_data.data() + o, std::max(p_t - rec_ticks[to + 4], 0.0));
}

double MoversNative::rec_yaw_at(int p_slot, double p_t) const {
	if (p_slot < 0 || (size_t)(p_slot + 1) * FLOATS > rec_data.size()) {
		return 0.0;
	}
	return yaw_at_raw(rec_data.data() + (size_t)p_slot * FLOATS, rec_ticks.data() + (size_t)p_slot * 5, rec_rate, p_t);
}

Vector2 MoversNative::rec_robot_carry(int p_slot) const {
	if (p_slot < 0 || (size_t)(p_slot + 1) * FLOATS > rec_data.size()) {
		return Vector2();
	}
	double c_even = rec_tick - base_of(0, rec_epoch);
	double c_odd = rec_tick - base_of(1, rec_epoch);
	return robot_carry_raw(rec_data.data() + (size_t)p_slot * FLOATS, c_even, c_odd, rec_rate);
}

Vector3 MoversNative::rec_position(int p_slot) const {
	if (p_slot < 0 || (size_t)(p_slot + 1) * FLOATS > rec_data.size()) {
		return Vector3();
	}
	double c_even = to_f32_d(rec_tick - base_of(0, rec_epoch));
	double c_odd = to_f32_d(rec_tick - base_of(1, rec_epoch));
	return position_of(rec_data.data() + (size_t)p_slot * FLOATS, c_even, c_odd, rec_rate);
}

int MoversNative::rec_flags(int p_slot) const {
	if (p_slot < 0 || (size_t)(p_slot + 1) * FLOATS > rec_data.size()) {
		return 0;
	}
	return (int)rec_data[(size_t)p_slot * FLOATS + 12];
}

Dictionary MoversNative::rec_state(int p_slot) const {
	Dictionary out;
	if (p_slot < 0 || (size_t)(p_slot + 1) * FLOATS > rec_data.size()) {
		return out;
	}
	const float *d = rec_data.data() + (size_t)p_slot * FLOATS;
	int flags = (int)d[12];
	double c_even = to_f32_d(rec_tick - base_of(0, rec_epoch));
	double c_odd = to_f32_d(rec_tick - base_of(1, rec_epoch));
	double now = (flags & F_ODD) ? c_odd : c_even;
	double r = std::max(rec_rate, 1.0);
	if (flags & F_SIMULATED) {
		double since = std::max(now - (double)d[15], 0.0) / r;
		double grip_since = since;
		double carried_w = d[19];
		Vector2 at(d[0], d[1]);
		double speed_tpt = 0.0;
		double still_ticks = 0.0;
		double yaw = d[14];
		int out_flags = flags;
		if (flags & F_SIM_ORBIT) {
			double ang = (double)d[23] + std::max(now - (double)d[8], 0.0) * (double)d[22];
			at = Vector2(d[2], d[3]) + Vector2((float)std::cos(ang), (float)std::sin(ang)) * d[21];
			double sgn = d[22] >= 0.0f ? 1.0 : -1.0;
			double tang_yaw = std::atan2(std::sin(ang) * sgn, -std::cos(ang) * sgn);
			yaw = tang_yaw + wrapf_g((double)d[16] - tang_yaw, -PI_D, PI_D) * std::exp(-TURN_RATE * since);
			speed_tpt = std::fabs((double)d[21] * (double)d[22]);
		} else if (now < (double)d[9] && (double)d[9] > (double)d[8] + 1e-4) {
			double f = std::clamp((now - (double)d[8]) / ((double)d[9] - (double)d[8]), 0.0, 1.0);
			at = Vector2(d[0], d[1]).lerp(Vector2(d[2], d[3]), (float)f);
			speed_tpt = d[27];
			yaw = (double)d[14] + wrapf_g((double)d[16] - (double)d[14], -PI_D, PI_D) * std::exp(-TURN_RATE * since);
		} else if ((double)d[10] > (double)d[9] + 1e-4 && now < (double)d[10]) {
			double f = std::clamp((now - (double)d[9]) / ((double)d[10] - (double)d[9]), 0.0, 1.0);
			at = Vector2(d[2], d[3]).lerp(Vector2(d[4], d[5]), (float)f);
			speed_tpt = d[27];
			double since2 = std::max(now - std::max((double)d[15], (double)d[9]), 0.0) / r;
			yaw = (double)d[17] + wrapf_g((double)d[14] - (double)d[17], -PI_D, PI_D) * std::exp(-TURN_RATE * since2);
			bool has_c = (out_flags & F_CARGO) != 0;
			bool want_c = (flags & F_SIM_NEXT_CARGO) != 0;
			if (has_c != want_c) {
				carried_w = has_c ? 1.0 : 0.0;
				grip_since = since2;
			}
			out_flags = want_c ? (out_flags | F_CARGO) : (out_flags & ~F_CARGO);
		} else {
			bool had_leg2 = (double)d[10] > (double)d[9] + 1e-4;
			at = had_leg2 ? Vector2(d[4], d[5]) : Vector2(d[2], d[3]);
			double end_t = std::max((double)d[9], (double)d[10]);
			still_ticks = std::max(now - end_t, 0.0) + (double)d[25];
			if (had_leg2) {
				double since2 = std::max(now - std::max((double)d[15], (double)d[9]), 0.0) / r;
				bool has_c = (out_flags & F_CARGO) != 0;
				bool want_c = (flags & F_SIM_NEXT_CARGO) != 0;
				if (has_c != want_c) {
					carried_w = has_c ? 1.0 : 0.0;
					grip_since = since2;
				}
				out_flags = want_c ? (out_flags | F_CARGO) : (out_flags & ~F_CARGO);
				yaw = (double)d[17] + wrapf_g((double)d[14] - (double)d[17], -PI_D, PI_D) * std::exp(-TURN_RATE * since2);
			} else {
				yaw = (double)d[14] + wrapf_g((double)d[16] - (double)d[14], -PI_D, PI_D) * std::exp(-TURN_RATE * since);
			}
		}
		at += Vector2(d[6], d[7]) * (float)std::exp(-(double)d[24] * since);
		double spd = speed_tpt * r;
		out["pos"] = Vector3(at.x, d[13], at.y);
		out["yaw"] = yaw;
		out["walked"] = 0.0;
		out["speed"] = spd;
		out["average"] = spd;
		out["still"] = still_ticks / r;
		out["since"] = since;
		out["grip_since"] = grip_since;
		out["flags"] = out_flags;
		out["carried"] = Vector4(d[16], d[17], d[18], (float)carried_w);
		out["kind"] = Vector4(d[20], d[21], d[22], d[23]);
		return out;
	}
	double after = std::max(now - (double)d[15], 0.0);
	double lag = lag_after(d, after);
	double drawn = now - lag;
	double pace = 1.0 - (lag - lag_after(d, std::max(after - 1.0, 0.0)));
	Vector2 at(d[0], d[1]);
	double walked = 0.0;
	double speed = 0.0;
	double still = 0.0;
	if (drawn > (double)d[8]) {
		bool found = false;
		for (int i = 0; i < 3; i++) {
			Vector2 a(d[i * 2], d[i * 2 + 1]);
			Vector2 b(d[i * 2 + 2], d[i * 2 + 3]);
			double len = a.distance_to(b);
			double span = (double)d[9 + i] - (double)d[8 + i];
			if (!found && drawn <= (double)d[9 + i]) {
				double f = span > 1e-4 ? (drawn - (double)d[8 + i]) / span : 1.0;
				at = a.lerp(b, (float)f);
				speed = span > 1e-4 ? len / span : 0.0;
				walked += len * f;
				found = true;
			} else if (!found) {
				walked += len;
			}
		}
		if (!found) {
			Vector2 c2(d[4], d[5]);
			Vector2 d3(d[6], d[7]);
			double span = (double)d[11] - (double)d[10];
			double len = c2.distance_to(d3);
			double ext = d[23];
			if (span > 1e-4) {
				double f = (drawn - (double)d[10]) / span;
				if (f < ext) {
					speed = len / span;
				} else {
					still = drawn - ((double)d[10] + ext * span);
					f = ext;
				}
				at = c2.lerp(d3, (float)f);
				walked += len * (f - 1.0);
			} else {
				at = d3;
				still = drawn - (double)d[11];
			}
		}
	}
	double since = after / r;
	double turn = wrapf_g((double)d[16] - (double)d[17], -PI_D, PI_D);
	double average = drawn > (double)d[8] ? (walked / std::max(drawn - (double)d[8], 0.5) * pace * r) : 0.0;
	out["pos"] = Vector3(at.x, d[13], at.y);
	out["yaw"] = (double)d[17] + turn * std::exp(-TURN_RATE * since);
	out["walked"] = (double)d[14] + walked;
	out["speed"] = speed * pace * r;
	out["average"] = average;
	out["still"] = still / r;
	out["since"] = since;
	out["grip_since"] = since;
	out["flags"] = flags;
	out["carried"] = Vector4(d[16], d[17], d[18], d[19]);
	out["kind"] = Vector4(d[20], d[21], d[22], d[23]);
	return out;
}

bool MoversNative::store_any_active(const PackedInt32Array &p_slots, int p_count, double p_c_even, double p_c_odd, double p_inv_rate) const {
	int n = std::min((int)p_slots.size(), p_count);
	const float *data = rec_data.data();
	const int64_t dsize = (int64_t)rec_data.size();
	const int32_t *slots = p_slots.ptr();
	for (int i = 0; i < n; i++) {
		int slot = slots[i];
		if (slot < 0) {
			continue;
		}
		int64_t o = (int64_t)slot * FLOATS;
		if (o + 28 >= dsize) {
			return true;
		}
		if (slot_active(data + o, p_c_even, p_c_odd, p_inv_rate)) {
			return true;
		}
	}
	return false;
}

PackedFloat32Array MoversNative::store_write_xforms(const PackedInt32Array &p_slots, int p_count,
		const PackedFloat32Array &p_buf, double p_c_even, double p_c_odd, double p_inv_rate, int p_mode) {
	int n = std::min((int)p_slots.size(), p_count);
	last_skipped = 0;
	PackedFloat32Array out = p_buf;
	if (n <= 0 || out.size() < n * STRIDE) {
		return out;
	}
	const float *data = rec_data.data();
	const int64_t dsize = (int64_t)rec_data.size();
	const int32_t *slots = p_slots.ptr();
	float *buf = out.ptrw();
	int skipped = 0;
	for (int i = 0; i < n; i++) {
		int slot = slots[i];
		if (slot < 0 || (int64_t)(slot + 1) * FLOATS > dsize) {
			skipped++;
			continue;
		}
		float *o = buf + (int64_t)i * STRIDE;
		xform(data + (int64_t)slot * FLOATS, p_c_even, p_c_odd, p_inv_rate, o);
		if (p_mode == 1) {
			o[12] = 0.0f;
			o[13] = 1.0f;
			o[14] = (float)(slot + 1);
			o[15] = 1.0f;
		} else {
			o[12] = (float)slot;
			o[13] = 1.0f;
		}
	}
	last_skipped = skipped;
	return out;
}

PackedVector3Array MoversNative::store_positions(const PackedInt32Array &p_slots, int p_count,
		double p_c_even, double p_c_odd, double p_rate) const {
	int n = std::min((int)p_slots.size(), p_count);
	PackedVector3Array out;
	if (n <= 0) {
		return out;
	}
	out.resize(n);
	Vector3 *o = out.ptrw();
	const float *data = rec_data.data();
	const int64_t dsize = (int64_t)rec_data.size();
	const int32_t *slots = p_slots.ptr();
	for (int i = 0; i < n; i++) {
		int slot = slots[i];
		if (slot < 0 || (int64_t)(slot + 1) * FLOATS > dsize) {
			o[i] = Vector3();
			continue;
		}
		o[i] = position_of(data + (int64_t)slot * FLOATS, p_c_even, p_c_odd, p_rate);
	}
	return out;
}

PackedInt32Array MoversNative::cargo_dropped(const PackedFloat32Array &p_data, const PackedInt32Array &p_slots,
		const PackedByteArray &p_live, double p_c_even, double p_c_odd) {
	PackedInt32Array out;
	const int n = (int)std::min(p_slots.size(), p_live.size());
	const float *data = p_data.ptr();
	const int64_t dsize = p_data.size();
	for (int i = 0; i < n; i++) {
		const int slot = p_slots[i];
		if (p_live[i] == 0 || slot < 0) {
			continue;
		}
		const int64_t o = (int64_t)slot * FLOATS;
		if (o + 15 >= dsize) {
			continue;
		}
		const int flags = (int)data[o + 12];
		if ((flags & F_SIMULATED) == 0 || (flags & F_CARGO) == 0 || (flags & F_SIM_NEXT_CARGO) != 0) {
			continue;
		}
		if ((double)data[o + 9] <= (double)data[o + 8] + 1e-4) {
			continue;
		}
		const double now = (flags & F_ODD) ? p_c_odd : p_c_even;
		if (now >= (double)data[o + 9]) {
			out.push_back(i);
		}
	}
	return out;
}

PackedInt32Array MoversNative::store_find_sim_leg2_dropped(const PackedInt32Array &p_slots, int p_count,
		double p_c_even, double p_c_odd) const {
	PackedInt32Array out;
	int n = std::min((int)p_slots.size(), p_count);
	const int32_t *slots = p_slots.ptr();
	const float *data = rec_data.data();
	const int64_t dsize = (int64_t)rec_data.size();
	for (int i = 0; i < n; i++) {
		int slot = slots[i];
		if (slot < 0) {
			continue;
		}
		int64_t o = (int64_t)slot * FLOATS;
		if (o + 15 >= dsize) {
			continue;
		}
		int flags = (int)data[o + 12];
		if ((flags & F_SIMULATED) == 0 || (flags & F_CARGO) == 0 || (flags & F_SIM_NEXT_CARGO) != 0) {
			continue;
		}
		if (data[o + 9] <= data[o + 8] + 1e-4f) {
			continue;
		}
		double now = (flags & F_ODD) ? p_c_odd : p_c_even;
		if (now >= (double)data[o + 9]) {
			out.push_back(i);
		}
	}
	return out;
}

// ============================================================================
// movers.gd bulk mv ingest
// ============================================================================

void MoversNative::mv_register(int p_unit, int p_proto_id, int p_fixed_x, int p_fixed_y, int p_last_orient,
		bool p_oriented, int p_slot, int p_rec_flags, double p_height, const Vector4 &p_kind,
		double p_to_tick, double p_yaw_goal, double p_key_gap, double p_lag, double p_walked,
		bool p_fogged, bool p_recorded, bool p_is_bot, bool p_is_creature, const Array &p_ticks,
		const Array &p_spots, const Vector3 &p_target, const Vector3 &p_from, int p_cell_x, int p_cell_z) {
	MvTrack &tr = mv_tracks[p_unit];
	tr.unit = p_unit;
	tr.proto_id = p_proto_id;
	tr.fixed_x = p_fixed_x;
	tr.fixed_y = p_fixed_y;
	tr.last_orient = p_last_orient;
	tr.oriented = p_oriented;
	tr.slot = p_slot;
	tr.rec_flags = p_rec_flags;
	tr.height = p_height;
	tr.k0 = p_kind.x;
	tr.k1 = p_kind.y;
	tr.k2 = p_kind.z;
	tr.loop = p_kind.y > 0.0f ? TAU_D / (double)p_kind.y : 0.0;
	tr.to_tick = p_to_tick;
	tr.yaw_goal = p_yaw_goal;
	tr.key_gap = p_key_gap;
	tr.lag = p_lag;
	tr.walked = p_walked;
	tr.fogged = p_fogged;
	tr.recorded = p_recorded;
	tr.is_bot = p_is_bot;
	tr.is_creature = p_is_creature;
	tr.seen = true;
	tr.missing = 0;
	tr.target_x = p_target.x;
	tr.target_z = p_target.z;
	tr.from_x = p_from.x;
	tr.from_z = p_from.z;
	tr.cell_x = p_cell_x;
	tr.cell_z = p_cell_z;
	int nt = (int)p_ticks.size();
	int ns = (int)p_spots.size();
	int count = std::min(nt, ns);
	tr.ticks.resize((size_t)count);
	tr.spots_x.resize((size_t)count);
	tr.spots_z.resize((size_t)count);
	for (int i = 0; i < count; i++) {
		tr.ticks[(size_t)i] = variant_to_double(p_ticks[i]);
		Vector3 sp = p_spots[i];
		tr.spots_x[(size_t)i] = sp.x;
		tr.spots_z[(size_t)i] = sp.z;
	}
}

void MoversNative::mv_unregister(int p_unit) {
	mv_tracks.erase(p_unit);
}

void MoversNative::mv_clear() {
	mv_tracks.clear();
}

void MoversNative::mv_set_fogged(int p_unit, bool p_fogged) {
	auto it = mv_tracks.find(p_unit);
	if (it != mv_tracks.end()) {
		it->second.fogged = p_fogged;
	}
}

void MoversNative::mv_set_slot(int p_unit, int p_slot, int p_rec_flags, const Vector4 &p_kind) {
	auto it = mv_tracks.find(p_unit);
	if (it != mv_tracks.end()) {
		it->second.slot = p_slot;
		it->second.rec_flags = p_rec_flags;
		it->second.k0 = p_kind.x;
		it->second.k1 = p_kind.y;
		it->second.k2 = p_kind.z;
		it->second.loop = p_kind.y > 0.0f ? TAU_D / (double)p_kind.y : 0.0;
	}
}

double MoversNative::mv_get_to_tick(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	return it != mv_tracks.end() ? it->second.to_tick : -1.0;
}

void MoversNative::mv_set_to_tick(int p_unit, double p_v) {
	auto it = mv_tracks.find(p_unit);
	if (it != mv_tracks.end()) {
		it->second.to_tick = p_v;
	}
}

double MoversNative::mv_get_yaw_goal(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	return it != mv_tracks.end() ? it->second.yaw_goal : 0.0;
}

void MoversNative::mv_set_yaw_goal(int p_unit, double p_v) {
	auto it = mv_tracks.find(p_unit);
	if (it != mv_tracks.end()) {
		it->second.yaw_goal = p_v;
	}
}

Vector3 MoversNative::mv_get_target(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	if (it == mv_tracks.end()) {
		return Vector3();
	}
	return Vector3((float)it->second.target_x, (float)it->second.height, (float)it->second.target_z);
}

void MoversNative::mv_set_target(int p_unit, const Vector3 &p_v) {
	auto it = mv_tracks.find(p_unit);
	if (it != mv_tracks.end()) {
		it->second.target_x = p_v.x;
		it->second.target_z = p_v.z;
	}
}

Vector3 MoversNative::mv_get_from(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	if (it == mv_tracks.end()) {
		return Vector3();
	}
	return Vector3((float)it->second.from_x, (float)it->second.height, (float)it->second.from_z);
}

Vector2i MoversNative::mv_get_fixed(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	if (it == mv_tracks.end()) {
		return Vector2i();
	}
	return Vector2i(it->second.fixed_x, it->second.fixed_y);
}

int MoversNative::mv_get_last_orient(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	return it != mv_tracks.end() ? it->second.last_orient : MV_NO_ORIENTATION;
}

bool MoversNative::mv_get_oriented(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	return it != mv_tracks.end() ? it->second.oriented : false;
}

double MoversNative::mv_get_lag(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	return it != mv_tracks.end() ? it->second.lag : -1.0;
}

double MoversNative::mv_get_walked(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	return it != mv_tracks.end() ? it->second.walked : 0.0;
}

double MoversNative::mv_get_key_gap(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	return it != mv_tracks.end() ? it->second.key_gap : 2.0;
}

Array MoversNative::mv_get_ticks(int p_unit) const {
	Array out;
	auto it = mv_tracks.find(p_unit);
	if (it == mv_tracks.end()) {
		return out;
	}
	out.resize((int64_t)it->second.ticks.size());
	for (size_t i = 0; i < it->second.ticks.size(); i++) {
		out[(int64_t)i] = it->second.ticks[i];
	}
	return out;
}

Array MoversNative::mv_get_spots(int p_unit) const {
	Array out;
	auto it = mv_tracks.find(p_unit);
	if (it == mv_tracks.end()) {
		return out;
	}
	size_t n = it->second.spots_x.size();
	out.resize((int64_t)n);
	float h = (float)it->second.height;
	for (size_t i = 0; i < n; i++) {
		out[(int64_t)i] = Vector3((float)it->second.spots_x[i], h, (float)it->second.spots_z[i]);
	}
	return out;
}

bool MoversNative::mv_was_seen(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	return it != mv_tracks.end() ? it->second.seen : false;
}

double MoversNative::mv_speed_of(int p_unit) const {
	auto it = mv_tracks.find(p_unit);
	if (it == mv_tracks.end()) {
		return 0.0;
	}
	const MvTrack &tr = it->second;
	size_t n = tr.ticks.size();
	if (n < 2 || tr.spots_x.size() < 2) {
		return 0.0;
	}
	double dt = tr.ticks[n - 1] - tr.ticks[n - 2];
	if (dt <= 0.0) {
		return 0.0;
	}
	double dx = tr.spots_x[n - 1] - tr.spots_x[n - 2];
	double dz = tr.spots_z[n - 1] - tr.spots_z[n - 2];
	return std::min(60.0, std::sqrt(dx * dx + dz * dz) * 60.0 / dt);
}

PackedInt32Array MoversNative::mv_end_frame(int p_missing_frames) {
	PackedInt32Array gone;
	for (auto &kv : mv_tracks) {
		MvTrack &tr = kv.second;
		if (tr.seen) {
			tr.missing = 0;
			tr.seen = false;
		} else {
			tr.missing++;
			if (tr.missing >= p_missing_frames) {
				gone.push_back(tr.unit);
			}
		}
	}
	return gone;
}

Array MoversNative::mv_ingest(const Variant &p_list, bool p_deltas, int p_puppet_unit, double p_tick,
		double p_stale_gap, double p_now, double p_clock_gap, double p_gap_goal, double p_ease,
		double p_delay_sends, double p_teleport, double p_train_speed, double p_still_ticks,
		double p_grid_size, bool p_fogging, const Ref<MoversNative> &p_store) {
	PackedInt32Array fallback;
	PackedInt32Array grid_moves;
	// (float64: a unit number above 16,777,216 doesn't fit a float32 exactly)
	PackedFloat64Array creature_placed;
	PackedFloat64Array fog_checks;

	auto process_one = [&](int32_t unit, int32_t proto_id, int32_t x, int32_t y, int32_t orient) {
		if (unit == p_puppet_unit) {
			return;
		}
		auto it = mv_tracks.find(unit);
		if (it == mv_tracks.end() || it->second.proto_id != proto_id || it->second.slot < 0) {
			fallback.push_back(unit);
			fallback.push_back(proto_id);
			fallback.push_back(x);
			fallback.push_back(y);
			fallback.push_back(orient);
			return;
		}
		MvTrack &tr = it->second;
		tr.seen = true;
		tr.missing = 0;
		if (tr.to_tick >= 0.0 && x == tr.fixed_x && y == tr.fixed_y
				&& orient == tr.last_orient && (p_tick - tr.to_tick) <= p_stale_gap) {
			if (p_tick > tr.to_tick) {
				tr.from_x = tr.target_x;
				tr.from_z = tr.target_z;
			}
			tr.to_tick = p_tick;
			return;
		}
		double px = (double)x / 256.0;
		double pz = (double)y / 256.0;
		double move_dt = !tr.ticks.empty() ? (p_tick - tr.ticks.back()) : (p_tick - tr.to_tick);
		double teleport = std::max(p_teleport, move_dt * p_train_speed);
		double dx_t = px - tr.target_x;
		double dz_t = pz - tr.target_z;
		bool fresh = tr.to_tick < 0.0 || (dx_t * dx_t + dz_t * dz_t) > teleport * teleport
				|| (p_tick - tr.to_tick) > p_stale_gap;
		bool changed = fresh;
		if (fresh) {
			tr.ticks.clear();
			tr.spots_x.clear();
			tr.spots_z.clear();
			tr.from_x = px;
			tr.from_z = pz;
		} else if (p_tick > tr.to_tick) {
			tr.from_x = tr.target_x;
			tr.from_z = tr.target_z;
		}
		if (tr.ticks.empty()) {
			tr.ticks.push_back(p_tick);
			tr.spots_x.push_back(px);
			tr.spots_z.push_back(pz);
		} else {
			double lx = tr.spots_x.back();
			double lz = tr.spots_z.back();
			// Compare as float32 Vector3 components to match GDScript pos != m.spots[-1].
			bool pos_diff = ((float)px != (float)lx) || ((float)pz != (float)lz);
			if (p_tick > tr.ticks.back() && pos_diff) {
				double since = p_tick - tr.ticks.back();
				if (since > std::max(tr.key_gap * 3.0, p_still_ticks)) {
					tr.ticks.push_back(p_tick - tr.key_gap);
					tr.spots_x.push_back(lx);
					tr.spots_z.push_back(lz);
				} else {
					tr.key_gap = lerp_d(tr.key_gap, std::clamp(since, 1.0, p_still_ticks), 0.5);
				}
				double wdx = px - lx;
				double wdz = pz - lz;
				tr.walked += std::sqrt(wdx * wdx + wdz * wdz);
				tr.ticks.push_back(p_tick);
				tr.spots_x.push_back(px);
				tr.spots_z.push_back(pz);
				changed = true;
				double keep = std::max(tr.lag, p_clock_gap * p_delay_sends) + tr.key_gap * 2.0;
				while (tr.ticks.size() > (size_t)MV_HISTORY_MAX
						|| (tr.ticks.size() > (size_t)MV_HISTORY && tr.ticks[1] < p_tick - keep)) {
					tr.ticks.erase(tr.ticks.begin());
					tr.spots_x.erase(tr.spots_x.begin());
					tr.spots_z.erase(tr.spots_z.begin());
				}
			} else if (p_tick == tr.ticks.back() && pos_diff) {
				tr.spots_x.back() = px;
				tr.spots_z.back() = pz;
				changed = true;
			}
		}
		tr.to_tick = p_tick;
		tr.target_x = px;
		tr.target_z = pz;
		tr.proto_id = proto_id;
		tr.fixed_x = x;
		tr.fixed_y = y;
		tr.last_orient = orient;
		tr.oriented = orient != MV_NO_ORIENTATION;
		double goal_was = tr.yaw_goal;
		if (tr.oriented) {
			tr.yaw_goal = -((double)orient / 1000.0) * TAU_D;
		} else {
			double sx = tr.target_x - tr.from_x;
			double sz = tr.target_z - tr.from_z;
			if (sx * sx + sz * sz > 0.0004) {
				tr.yaw_goal = std::atan2(-sx, -sz);
			}
		}
		if (changed || std::fabs(tr.yaw_goal - goal_was) > 0.0001) {
			if (p_now >= 0.0 && !tr.ticks.empty() && p_store.is_valid()) {
				double want = std::max(p_clock_gap * p_delay_sends, tr.key_gap + p_clock_gap);
				double yaw0 = tr.yaw_goal;
				double c0 = 0.0;
				double c1 = 0.0;
				double l0 = tr.lag >= 0.0 ? tr.lag : want;
				if (tr.recorded) {
					yaw0 = p_store->rec_yaw_at(tr.slot, p_now);
					l0 = p_store->rec_lag_at(tr.slot, p_now);
					if (tr.is_bot) {
						Vector2 carry = p_store->rec_robot_carry(tr.slot);
						c0 = carry.x;
						c1 = carry.y;
					}
				}
				if (fresh && tr.oriented) {
					yaw0 = tr.yaw_goal;
				}
				tr.recorded = true;
				tr.lag = l0;
				int flags = tr.rec_flags | (tr.fogged ? F_HIDDEN : 0);
				double ext = tr.key_gap <= 4.0 ? 1.5 : 1.0;
				p_store->rec_write_raw(tr.slot, tr.spots_x.data(), tr.spots_z.data(), tr.ticks.data(),
						(int)tr.ticks.size(), flags, tr.height, tr.walked, tr.loop, p_now, l0,
						p_clock_gap, p_gap_goal, tr.key_gap, p_ease, yaw0, tr.yaw_goal, c0, c1,
						tr.k0, tr.k1, tr.k2, ext);
				if (tr.is_bot) {
					int32_t ncx = (int32_t)std::floor(tr.target_x / p_grid_size);
					int32_t ncz = (int32_t)std::floor(tr.target_z / p_grid_size);
					if (ncx != tr.cell_x || ncz != tr.cell_z) {
						tr.cell_x = ncx;
						tr.cell_z = ncz;
						grid_moves.push_back(unit);
						grid_moves.push_back(ncx);
						grid_moves.push_back(ncz);
					}
				} else if (tr.is_creature) {
					creature_placed.push_back((double)unit);
					creature_placed.push_back(tr.target_x);
					creature_placed.push_back(tr.height);
					creature_placed.push_back(tr.target_z);
				}
				if (p_fogging) {
					fog_checks.push_back((double)unit);
					fog_checks.push_back(tr.target_x);
					fog_checks.push_back(tr.target_z);
				}
			}
		}
	};

	Variant::Type vt = p_list.get_type();
	if (vt == Variant::PACKED_INT32_ARRAY) {
		PackedInt32Array arr = p_list;
		int64_t n = arr.size() - 4;
		const int32_t *p = arr.ptr();
		for (int64_t i = 0; i < n; i += 5) {
			process_one(p[i], p[i + 1], p[i + 2], p[i + 3], p[i + 4]);
		}
	} else if (vt == Variant::PACKED_INT64_ARRAY) {
		PackedInt64Array arr = p_list;
		int64_t n = arr.size() - 4;
		const int64_t *p = arr.ptr();
		for (int64_t i = 0; i < n; i += 5) {
			process_one((int32_t)p[i], (int32_t)p[i + 1], (int32_t)p[i + 2], (int32_t)p[i + 3], (int32_t)p[i + 4]);
		}
	} else if (vt == Variant::ARRAY) {
		Array arr = p_list;
		int32_t u = 0, pr = 0, px = 0, py = 0;
		int64_t sz = arr.size();
		for (int64_t i = 0; i < sz; i++) {
			Variant rv = arr[i];
			if (rv.get_type() != Variant::ARRAY) {
				continue;
			}
			Array r = rv;
			if (r.size() < 4) {
				continue;
			}
			if (p_deltas) {
				u += (int32_t)variant_to_int64(r[0]);
				pr += (int32_t)variant_to_int64(r[1]);
				px += (int32_t)variant_to_int64(r[2]);
				py += (int32_t)variant_to_int64(r[3]);
			} else {
				u = (int32_t)variant_to_int64(r[0]);
				pr = (int32_t)variant_to_int64(r[1]);
				px = (int32_t)variant_to_int64(r[2]);
				py = (int32_t)variant_to_int64(r[3]);
			}
			int32_t ori = r.size() >= 5 ? (int32_t)variant_to_int64(r[4], MV_NO_ORIENTATION) : MV_NO_ORIENTATION;
			process_one(u, pr, px, py, ori);
		}
	}

	Array res;
	res.resize(4);
	res[0] = fallback;
	res[1] = grid_moves;
	res[2] = creature_placed;
	res[3] = fog_checks;
	return res;
}

// ============================================================================
// robot_swarm.gd + docking shrink + sparks
// ============================================================================

PackedFloat32Array MoversNative::robot_write_identity(const PackedInt32Array &p_slots, int p_count,
		const PackedFloat32Array &p_buf) const {
	int n = std::min((int)p_slots.size(), p_count);
	PackedFloat32Array out = p_buf;
	if (n <= 0 || out.size() < n * STRIDE) {
		return out;
	}
	const int32_t *slots = p_slots.ptr();
	float *buf = out.ptrw();
	for (int i = 0; i < n; i++) {
		float *o = buf + (int64_t)i * STRIDE;
		o[0] = 1.0f;
		o[1] = 0.0f;
		o[2] = 0.0f;
		o[3] = 0.0f;
		o[4] = 0.0f;
		o[5] = 1.0f;
		o[6] = 0.0f;
		o[7] = 0.0f;
		o[8] = 0.0f;
		o[9] = 0.0f;
		o[10] = 1.0f;
		o[11] = 0.0f;
		o[12] = (float)slots[i];
		o[13] = 0.0f;
		o[14] = 0.0f;
		o[15] = 0.0f;
	}
	return out;
}

double MoversNative::robot_hinge_radius(const PackedVector3Array &p_verts, const Vector3 &p_pivot) const {
	int64_t nv = p_verts.size();
	if (nv <= 0) {
		return 0.28;
	}
	const Vector3 *vp = p_verts.ptr();
	double sum_r = 0.0;
	int n = 0;
	float y_min = p_pivot.y - 0.06f;
	for (int64_t i = 0; i < nv; i++) {
		const Vector3 &v = vp[i];
		if (v.y >= y_min) {
			double dx = (double)v.x - p_pivot.x;
			double dz = (double)v.z - p_pivot.z;
			sum_r += std::sqrt(dx * dx + dz * dz);
			n++;
		}
	}
	if (n <= 0) {
		return 0.28;
	}
	return std::clamp(sum_r / (double)n, 0.12, 0.40);
}

Array MoversNative::robot_step_sparks(const Ref<MoversNative> &p_store, const PackedFloat32Array &p_data,
		const PackedInt32Array &p_slots, const PackedByteArray &p_hidden,
		const PackedFloat32Array &p_timers, int p_count, double p_step, double p_spark_every,
		double p_work_still, double p_now_tick, double p_inv_rate, uint32_t p_seed) const {
	int n = std::min((int)p_slots.size(), std::min(p_count, (int)p_timers.size()));
	PackedFloat32Array timers = p_timers;
	PackedFloat32Array emitted;
	if (n <= 0) {
		Array res;
		res.push_back(timers);
		res.push_back(emitted);
		return res;
	}
	const bool use_store = p_store.is_valid();
	const float *data = use_store ? p_store->rec_data.data() : p_data.ptr();
	const int64_t dsize = use_store ? (int64_t)p_store->rec_data.size() : p_data.size();
	const double *ticks = use_store ? p_store->rec_ticks.data() : nullptr;
	const double rate = use_store ? std::max(p_store->rec_rate, 1.0) : (1.0 / std::max(p_inv_rate, 1e-6));
	const double c_even = use_store ? to_f32_d(p_store->rec_tick - base_of(0, p_store->rec_epoch)) : 0.0;
	const double c_odd = use_store ? to_f32_d(p_store->rec_tick - base_of(1, p_store->rec_epoch)) : 0.0;
	const int32_t *slots = p_slots.ptr();
	const uint8_t *hidden = p_hidden.size() >= n ? p_hidden.ptr() : nullptr;
	float *tm = timers.ptrw();
	uint32_t rng = p_seed;

	for (int i = 0; i < n; i++) {
		if (hidden && hidden[i] != 0) {
			continue;
		}
		int slot = slots[i];
		if (slot < 0) {
			continue;
		}
		int64_t o = (int64_t)slot * FLOATS;
		if (o + FLOATS > dsize) {
			continue;
		}
		const float *d = data + o;
		int flags = (int)d[12];
		if ((flags & F_HIDDEN) != 0) {
			continue;
		}
		if ((flags & F_SIMULATED) != 0 && (flags & F_SIM_WORKING) == 0) {
			continue;
		}
		double last_t = 0.0;
		if (use_store) {
			size_t to = (size_t)slot * 5;
			if (flags & F_SIMULATED) {
				last_t = std::max(ticks[to + 1], ticks[to + 2]) - (double)d[25];
			} else {
				last_t = ticks[to + 3] + lag_after(d, std::max(p_now_tick - ticks[to + 4], 0.0));
			}
		} else {
			last_t = (double)d[11];
		}
		if ((p_now_tick - last_t) * p_inv_rate <= p_work_still) {
			continue;
		}
		float rem = tm[i] - (float)p_step;
		if (rem > 0.0f) {
			tm[i] = rem;
			continue;
		}
		tm[i] = (float)(p_spark_every * rand_range_d(rng, 0.6, 1.4));
		double yaw;
		Vector3 at;
		if ((flags & F_SIMULATED) != 0 && use_store) {
			at = position_of(d, c_even, c_odd, rate);
			yaw = yaw_at_raw(d, ticks + (size_t)slot * 5, rate, p_now_tick);
		} else {
			yaw = (double)d[17];
			at = Vector3(d[6], d[13], d[7]);
		}
		emitted.push_back((float)(at.x - 0.35 * std::sin(yaw)));
		emitted.push_back(at.y);
		emitted.push_back((float)(at.z - 0.35 * std::cos(yaw)));
		emitted.push_back((float)yaw);
	}
	Array res;
	res.push_back(timers);
	res.push_back(emitted);
	return res;
}

Array MoversNative::robot_step_charge_sparks(const Ref<MoversNative> &p_store, const PackedFloat32Array &p_data,
		const PackedInt32Array &p_slots, const PackedByteArray &p_charging,
		const PackedByteArray &p_hidden, const PackedFloat32Array &p_timers, int p_count,
		double p_step, double p_charge_every, uint32_t p_seed) const {
	int n = std::min((int)p_slots.size(), std::min(p_count, (int)p_timers.size()));
	PackedFloat32Array timers = p_timers;
	PackedFloat32Array emitted;
	if (n <= 0 || p_charging.size() < n) {
		Array res;
		res.push_back(timers);
		res.push_back(emitted);
		return res;
	}
	const bool use_store = p_store.is_valid();
	const float *data = use_store ? p_store->rec_data.data() : p_data.ptr();
	const int64_t dsize = use_store ? (int64_t)p_store->rec_data.size() : p_data.size();
	const double rate = use_store ? p_store->rec_rate : 60.0;
	const double c_even = use_store ? to_f32_d(p_store->rec_tick - base_of(0, p_store->rec_epoch)) : 0.0;
	const double c_odd = use_store ? to_f32_d(p_store->rec_tick - base_of(1, p_store->rec_epoch)) : 0.0;
	const int32_t *slots = p_slots.ptr();
	const uint8_t *charging = p_charging.ptr();
	const uint8_t *hidden = p_hidden.size() >= n ? p_hidden.ptr() : nullptr;
	float *tm = timers.ptrw();
	uint32_t rng = p_seed;

	for (int i = 0; i < n; i++) {
		if (charging[i] == 0 || (hidden && hidden[i] != 0)) {
			continue;
		}
		int slot = slots[i];
		if (slot < 0) {
			continue;
		}
		int64_t o = (int64_t)slot * FLOATS;
		if (o + FLOATS > dsize) {
			continue;
		}
		const float *d = data + o;
		if (((int)d[12] & F_HIDDEN) != 0) {
			continue;
		}
		float rem = tm[i] - (float)p_step;
		if (rem > 0.0f) {
			tm[i] = rem;
			continue;
		}
		tm[i] = (float)(p_charge_every * rand_range_d(rng, 0.7, 1.3));
		Vector3 at = position_of(d, c_even, c_odd, rate);
		emitted.push_back(at.x);
		emitted.push_back(at.y);
		emitted.push_back(at.z);
	}
	Array res;
	res.push_back(timers);
	res.push_back(emitted);
	return res;
}

PackedFloat32Array MoversNative::step_docking_batch(const PackedFloat32Array &p_in, double p_delta,
		double p_arc_lift, double p_end_scale) const {
	const int in_stride = 13;
	const int out_stride = 8;
	int64_t n = p_in.size() / in_stride;
	PackedFloat32Array out;
	if (n <= 0) {
		return out;
	}
	out.resize(n * out_stride);
	const float *in = p_in.ptr();
	float *o = out.ptrw();
	double dt = std::max(p_delta, 0.0);
	double turn_t = std::clamp(dt * 12.0, 0.0, 1.0);
	for (int64_t i = 0; i < n; i++) {
		const float *s = in + i * in_stride;
		float *d = o + i * out_stride;
		double elapsed = (double)s[0] + dt;
		double hover_dur = s[1];
		double dive_dur = s[2];
		double yaw = s[3];
		Vector3 start_pos(s[4], s[5], s[6]);
		Vector3 hover_pos(s[7], s[8], s[9]);
		Vector3 end_pos(s[10], s[11], s[12]);
		if (elapsed >= hover_dur + dive_dur) {
			d[0] = 1.0f; // finished
			d[1] = (float)elapsed;
			d[2] = end_pos.x;
			d[3] = end_pos.y;
			d[4] = end_pos.z;
			d[5] = (float)p_end_scale;
			d[6] = 0.0f;
			d[7] = (float)yaw;
			continue;
		}
		Vector3 pos = hover_pos;
		double scale_val = 1.0;
		double thr_pitch = 0.0;
		double gx = (double)hover_pos.x - start_pos.x;
		double gz = (double)hover_pos.z - start_pos.z;
		if (elapsed < hover_dur) {
			double u = smoothstep_d(0.0, 1.0, elapsed / std::max(hover_dur, 0.001));
			pos = start_pos.lerp(hover_pos, (float)u);
			thr_pitch = -0.22 * (1.0 - u);
		} else {
			double t2 = std::clamp((elapsed - hover_dur) / std::max(dive_dur, 0.001), 0.0, 1.0);
			double u2 = t2 * t2 * (3.0 - 2.0 * t2);
			Vector3 mid = (hover_pos + end_pos) * 0.5f + Vector3(0.0f, (float)p_arc_lift, 0.0f);
			pos = hover_pos.lerp(mid, (float)u2).lerp(mid.lerp(end_pos, (float)u2), (float)u2);
			scale_val = lerp_d(1.0, p_end_scale, std::pow(u2, 1.4));
			thr_pitch = 0.9 * u2;
			gx = (double)end_pos.x - pos.x;
			gz = (double)end_pos.z - pos.z;
		}
		if (gx * gx + gz * gz > 1e-4) {
			double goal_yaw = std::atan2(-gx, -gz);
			yaw = lerp_angle_d(yaw, goal_yaw, turn_t);
		}
		d[0] = 0.0f;
		d[1] = (float)elapsed;
		d[2] = pos.x;
		d[3] = pos.y;
		d[4] = pos.z;
		d[5] = (float)scale_val;
		d[6] = (float)thr_pitch;
		d[7] = (float)yaw;
	}
	return out;
}

// ============================================================================
// robot_items.gd buffer packing
// ============================================================================

PackedFloat32Array MoversNative::pack_robot_items_batch(const Ref<MoversNative> &p_store, const PackedFloat32Array &p_data,
		const PackedInt32Array &p_slots, int p_count, const PackedFloat32Array &p_yz,
		const PackedFloat32Array &p_kp, bool p_write_custom, const PackedFloat32Array &p_buf,
		double p_c_even, double p_c_odd, double p_inv_rate, const PackedFloat32Array &p_drop_ages,
		const PackedVector3Array &p_drop_starts, const PackedFloat32Array &p_drop_end_ys,
		const PackedFloat32Array &p_drop_yaws, const PackedFloat32Array &p_drop_scales,
		double p_drop_dur, double p_drop_spin) {
	int n = std::max(0, std::min((int)p_slots.size(), p_count));
	int drop_cnt = std::min({ (int)p_drop_ages.size(), (int)p_drop_starts.size(),
			(int)p_drop_end_ys.size(), (int)p_drop_yaws.size(), (int)p_drop_scales.size() });
	PackedFloat32Array out = p_buf;
	int total = n + drop_cnt;
	if (total <= 0 || out.size() < total * STRIDE) {
		return out;
	}
	const bool use_store = p_store.is_valid();
	const float *data = use_store ? p_store->rec_data.data() : p_data.ptr();
	const int64_t dsize = use_store ? (int64_t)p_store->rec_data.size() : p_data.size();
	const int32_t *slots = p_slots.ptr();
	const float *yz = p_yz.ptr();
	const float *kp = p_kp.ptr();
	float *buf = out.ptrw();
	int skipped = 0;

	for (int i = 0; i < n; i++) {
		int slot = slots[i];
		if (slot < 0 || (int64_t)(slot + 1) * FLOATS > dsize) {
			skipped++;
			continue;
		}
		float *o = buf + (int64_t)i * STRIDE;
		xform(data + (int64_t)slot * FLOATS, p_c_even, p_c_odd, p_inv_rate, o);
		o[12] = (float)slot;
		o[13] = 1.0f;
		if (p_write_custom && i < p_yz.size() && i < p_kp.size()) {
			o[14] = yz[i];
			o[15] = kp[i];
		}
	}
	last_skipped = skipped;

	if (drop_cnt > 0) {
		const float *ages = p_drop_ages.ptr();
		const Vector3 *starts = p_drop_starts.ptr();
		const float *end_ys = p_drop_end_ys.ptr();
		const float *yaws = p_drop_yaws.ptr();
		const float *scales = p_drop_scales.ptr();
		double dur = std::max(p_drop_dur, 1e-4);
		for (int i = 0; i < drop_cnt; i++) {
			double t = std::clamp((double)ages[i] / dur, 0.0, 1.0);
			double fall = t * t;
			double y = lerp_d((double)starts[i].y, (double)end_ys[i], fall);
			double sc = (double)scales[i] * std::max(1.0 - fall, 0.001);
			double yaw = (double)yaws[i] + t * p_drop_spin;
			float c = (float)(std::cos(yaw) * sc);
			float s = (float)(std::sin(yaw) * sc);
			float *o = buf + (int64_t)(n + i) * STRIDE;
			o[0] = c;
			o[1] = 0.0f;
			o[2] = s;
			o[3] = starts[i].x;
			o[4] = 0.0f;
			o[5] = (float)sc;
			o[6] = 0.0f;
			o[7] = (float)y;
			o[8] = -s;
			o[9] = 0.0f;
			o[10] = c;
			o[11] = starts[i].z;
			o[12] = -2.0f;
			o[13] = 0.0f;
			o[14] = 0.0f;
			o[15] = 0.0f;
		}
	}
	return out;
}

PackedFloat32Array MoversNative::pack_robot_item_drops(const PackedFloat32Array &p_buf, int p_offset_count,
		const PackedFloat32Array &p_drop_ages, const PackedVector3Array &p_drop_starts,
		const PackedFloat32Array &p_drop_end_ys, const PackedFloat32Array &p_drop_yaws,
		const PackedFloat32Array &p_drop_scales, double p_drop_dur, double p_drop_spin) const {
	int drop_cnt = std::min({ (int)p_drop_ages.size(), (int)p_drop_starts.size(),
			(int)p_drop_end_ys.size(), (int)p_drop_yaws.size(), (int)p_drop_scales.size() });
	PackedFloat32Array out = p_buf;
	if (p_offset_count < 0 || drop_cnt <= 0 || out.size() < (int64_t)(p_offset_count + drop_cnt) * STRIDE) {
		return out;
	}
	float *buf = out.ptrw();
	const float *ages = p_drop_ages.ptr();
	const Vector3 *starts = p_drop_starts.ptr();
	const float *end_ys = p_drop_end_ys.ptr();
	const float *yaws = p_drop_yaws.ptr();
	const float *scales = p_drop_scales.ptr();
	double dur = std::max(p_drop_dur, 1e-4);
	for (int i = 0; i < drop_cnt; i++) {
		double t = std::clamp((double)ages[i] / dur, 0.0, 1.0);
		double fall = t * t;
		double y = lerp_d((double)starts[i].y, (double)end_ys[i], fall);
		double sc = (double)scales[i] * std::max(1.0 - fall, 0.001);
		double yaw = (double)yaws[i] + t * p_drop_spin;
		float c = (float)(std::cos(yaw) * sc);
		float s = (float)(std::sin(yaw) * sc);
		float *o = buf + (int64_t)(p_offset_count + i) * STRIDE;
		o[0] = c;
		o[1] = 0.0f;
		o[2] = s;
		o[3] = starts[i].x;
		o[4] = 0.0f;
		o[5] = (float)sc;
		o[6] = 0.0f;
		o[7] = (float)y;
		o[8] = -s;
		o[9] = 0.0f;
		o[10] = c;
		o[11] = starts[i].z;
		o[12] = -2.0f;
		o[13] = 0.0f;
		o[14] = 0.0f;
		o[15] = 0.0f;
	}
	return out;
}

AABB MoversNative::robot_batch_bounds(const PackedFloat32Array &p_buf, int p_total, double p_kind_pad) const {
	const int cap_entries = (int)(p_buf.size() / STRIDE);
	const int count = std::min(p_total, cap_entries);
	if (count <= 0) {
		return AABB();
	}
	const float *buf = p_buf.ptr();
	float lo_x = buf[3];
	float lo_y = buf[7];
	float lo_z = buf[11];
	float hi_x = lo_x;
	float hi_y = lo_y;
	float hi_z = lo_z;
	for (int i = 1; i < count; i++) {
		const int o = i * STRIDE;
		const float x = buf[o + 3];
		const float y = buf[o + 7];
		const float z = buf[o + 11];
		if (x < lo_x) lo_x = x;
		if (y < lo_y) lo_y = y;
		if (z < lo_z) lo_z = z;
		if (x > hi_x) hi_x = x;
		if (y > hi_y) hi_y = y;
		if (z > hi_z) hi_z = z;
	}
	if (lo_x > hi_x) {
		return AABB();
	}
	const float pad = (float)p_kind_pad;
	return AABB(
		Vector3(lo_x - pad, lo_y - 4.0f, lo_z - pad),
		Vector3((hi_x - lo_x) + pad * 2.0f, (hi_y - lo_y) + 12.0f, (hi_z - lo_z) + pad * 2.0f)
	);
}

// ============================================================================
// creatures.gd buffer packing
// ============================================================================

PackedFloat32Array MoversNative::pack_creature_walkers_identity(const PackedInt32Array &p_slots, int p_count,
		int p_cell_x, int p_cell_y, double p_live_cell, const PackedFloat32Array &p_buf) const {
	int n = std::min((int)p_slots.size(), p_count);
	PackedFloat32Array out = p_buf;
	if (n <= 0 || out.size() < n * STRIDE) {
		return out;
	}
	const int32_t *slots = p_slots.ptr();
	float *buf = out.ptrw();
	float cx = (float)(((double)p_cell_x + 0.5) * p_live_cell);
	float cy = (float)(((double)p_cell_y + 0.5) * p_live_cell);
	for (int i = 0; i < n; i++) {
		float *o = buf + (int64_t)i * STRIDE;
		o[0] = 1.0f;
		o[1] = 0.0f;
		o[2] = 0.0f;
		o[3] = cx;
		o[4] = 0.0f;
		o[5] = 1.0f;
		o[6] = 0.0f;
		o[7] = 0.0f;
		o[8] = 0.0f;
		o[9] = 0.0f;
		o[10] = 1.0f;
		o[11] = cy;
		o[12] = 0.0f;
		o[13] = 0.0f;
		o[14] = (float)(slots[i] + 1);
		o[15] = 1.0f;
	}
	return out;
}

PackedFloat32Array MoversNative::combine_creature_layer_buf(const PackedFloat32Array &p_walkers_buf, int p_walkers_count,
		const PackedFloat32Array &p_posed_buf, int p_instance_count) const {
	int64_t wf = (int64_t)std::max(0, p_walkers_count) * STRIDE;
	if (wf > p_walkers_buf.size()) {
		wf = p_walkers_buf.size();
	}
	int64_t pf = p_posed_buf.size();
	int64_t total_f = std::max((int64_t)p_instance_count * STRIDE, wf + pf);
	PackedFloat32Array out;
	out.resize(total_f);
	float *dst = out.ptrw();
	if (wf > 0) {
		std::memcpy(dst, p_walkers_buf.ptr(), (size_t)wf * sizeof(float));
	}
	if (pf > 0) {
		std::memcpy(dst + wf, p_posed_buf.ptr(), (size_t)pf * sizeof(float));
	}
	if (total_f > wf + pf) {
		std::memset(dst + wf + pf, 0, (size_t)(total_f - wf - pf) * sizeof(float));
	}
	return out;
}

PackedFloat32Array MoversNative::pad_mm_buffer(const PackedFloat32Array &p_buf, int p_instance_count, int p_stride) const {
	int64_t target_f = (int64_t)p_instance_count * p_stride;
	if (p_buf.size() == target_f) {
		return p_buf;
	}
	PackedFloat32Array out;
	out.resize(target_f);
	int64_t copy_f = std::min((int64_t)p_buf.size(), target_f);
	float *dst = out.ptrw();
	if (copy_f > 0) {
		std::memcpy(dst, p_buf.ptr(), (size_t)copy_f * sizeof(float));
	}
	if (target_f > copy_f) {
		std::memset(dst + copy_f, 0, (size_t)(target_f - copy_f) * sizeof(float));
	}
	return out;
}

void MoversNative::register_creature_pose(const String &p_name, const Vector3 &p_at, const Vector3 &p_to,
		const Quaternion &p_turn, double p_scale) {
	CreaturePose cp;
	cp.at = p_at;
	cp.to = p_to;
	cp.turn = p_turn.normalized();
	cp.scale = p_scale;
	creature_poses[to_std_string(p_name)] = cp;
}

void MoversNative::clear_creature_poses() {
	creature_poses.clear();
}

Transform3D MoversNative::creature_posed_body(const Transform3D &p_xf, const String &p_pose_model,
		double p_amount, double p_scale) const {
	if (p_amount <= 0.0) {
		return p_xf;
	}
	auto it = creature_poses.find(to_std_string(p_pose_model));
	if (it == creature_poses.end()) {
		return p_xf;
	}
	const CreaturePose &cp = it->second;
	Vector3 at = cp.at * (float)p_scale;
	Vector3 to = cp.to * (float)p_scale;
	Quaternion q = Quaternion().slerp(cp.turn, (float)p_amount);
	float sc = (float)lerp_d(1.0, cp.scale, p_amount);
	Basis turn(q);
	turn.scale(Vector3(sc, sc, sc));
	Transform3D rel(turn, at.lerp(to, (float)p_amount) - turn.xform(at));
	return p_xf * rel;
}

Array MoversNative::creature_pack_corpses_and_puddles(const Array &p_xforms, const PackedFloat32Array &p_born,
		const PackedFloat32Array &p_life, const PackedInt32Array &p_model_idx,
		const PackedInt32Array &p_puddle_idx, const PackedFloat32Array &p_sizes,
		const PackedFloat32Array &p_lifts, int p_num_models, int p_num_puddles,
		double p_clock, double p_corpse_sink) const {
	int n = std::min({ (int)p_xforms.size(), (int)p_born.size(), (int)p_life.size(),
			(int)p_model_idx.size(), (int)p_puddle_idx.size(), (int)p_sizes.size(), (int)p_lifts.size() });
	std::vector<std::vector<float>> mbufs((size_t)std::max(0, p_num_models));
	std::vector<std::vector<float>> pbufs((size_t)std::max(0, p_num_puddles));
	const float *born = p_born.ptr();
	const float *life = p_life.ptr();
	const int32_t *midx = p_model_idx.ptr();
	const int32_t *pidx = p_puddle_idx.ptr();
	const float *sizes = p_sizes.ptr();
	const float *lifts = p_lifts.ptr();
	double inv_sink = 1.0 / std::max(p_corpse_sink, 1e-4);

	for (int i = 0; i < n; i++) {
		Transform3D xf = p_xforms[i];
		double sink = std::clamp((p_clock - (double)born[i] - (double)life[i]) * inv_sink, 0.0, 1.0);
		int mi = midx[i];
		if (mi >= 0 && mi < p_num_models) {
			Transform3D cxf = xf;
			cxf.origin.y -= (float)(sink * 0.6);
			std::vector<float> &mb = mbufs[(size_t)mi];
			size_t cur = mb.size();
			mb.resize(cur + 16);
			write_buf_xform(mb.data() + cur, cxf);
			mb[cur + 12] = 0.0f;
			mb[cur + 13] = 0.0f;
			mb[cur + 14] = 0.0f;
			mb[cur + 15] = 0.0f;
		}
		int pi = pidx[i];
		if (pi >= 0 && pi < p_num_puddles && sink < 1.0) {
			float k = (float)((double)sizes[i] * (1.0 - sink));
			std::vector<float> &pb = pbufs[(size_t)pi];
			size_t cur = pb.size();
			pb.resize(cur + 12);
			pb[cur + 0] = k;
			pb[cur + 1] = 0.0f;
			pb[cur + 2] = 0.0f;
			pb[cur + 3] = xf.origin.x;
			pb[cur + 4] = 0.0f;
			pb[cur + 5] = 1.0f;
			pb[cur + 6] = 0.0f;
			pb[cur + 7] = lifts[i];
			pb[cur + 8] = 0.0f;
			pb[cur + 9] = 0.0f;
			pb[cur + 10] = k;
			pb[cur + 11] = xf.origin.z;
		}
	}

	Array models_out;
	models_out.resize(std::max(0, p_num_models));
	for (int m = 0; m < p_num_models; m++) {
		PackedFloat32Array pf;
		const std::vector<float> &src = mbufs[(size_t)m];
		if (!src.empty()) {
			pf.resize((int64_t)src.size());
			std::memcpy(pf.ptrw(), src.data(), src.size() * sizeof(float));
		}
		models_out[m] = pf;
	}

	Array puddles_out;
	puddles_out.resize(std::max(0, p_num_puddles));
	for (int p = 0; p < p_num_puddles; p++) {
		PackedFloat32Array pf;
		const std::vector<float> &src = pbufs[(size_t)p];
		if (!src.empty()) {
			pf.resize((int64_t)src.size());
			std::memcpy(pf.ptrw(), src.data(), src.size() * sizeof(float));
		}
		puddles_out[p] = pf;
	}

	Array out;
	out.push_back(models_out);
	out.push_back(puddles_out);
	return out;
}

// ============================================================================
// demolishers.gd segment chain lerp + transform packing
// ============================================================================

void MoversNative::demolisher_sync_unit(int p_unit, const PackedInt32Array &p_protos, const PackedVector2Array &p_positions,
		const PackedFloat32Array &p_orients, const PackedInt32Array &p_model_indices,
		const PackedFloat32Array &p_scales, double p_head_lead, double p_teleport) {
	int n = std::min((int)p_protos.size(), std::min((int)p_positions.size(), (int)p_orients.size()));
	if (dem_units.find(p_unit) == dem_units.end()) {
		dem_order.push_back(p_unit);
	}
	DemUnit &du = dem_units[p_unit];
	du.parts.resize((size_t)n);
	const int32_t *pr = p_protos.ptr();
	const Vector2 *pos = p_positions.ptr();
	const float *ori = p_orients.ptr();
	const int32_t *mids = p_model_indices.ptr();
	const float *scales = p_scales.ptr();
	double tp2 = p_teleport * p_teleport;

	for (int i = 0; i < n; i++) {
		DemPart &part = du.parts[(size_t)i];
		double yaw = -(double)ori[i] * TAU_D;
		double ax = pos[i].x;
		double az = pos[i].y;
		float sc = i < p_scales.size() ? scales[i] : 1.0f;
		if (i == 0) {
			// Basis(Vector3.UP, yaw) * Vector3(0, 0, -HEAD_LEAD * scale)
			double lead = p_head_lead * (double)sc;
			ax += -std::sin(yaw) * lead;
			az += -std::cos(yaw) * lead;
		}
		int32_t proto_id = pr[i];
		int32_t midx = i < p_model_indices.size() ? mids[i] : -1;
		if (part.proto_id != proto_id) {
			part.proto_id = proto_id;
			part.model_idx = midx;
			part.scale = sc;
			part.from_x = (float)ax;
			part.from_z = (float)az;
			part.from_yaw = (float)yaw;
			part.cur_x = (float)ax;
			part.cur_z = (float)az;
			part.cur_yaw = (float)yaw;
		} else {
			part.model_idx = midx;
			part.scale = sc;
			double fx = part.cur_x;
			double fz = part.cur_z;
			double dx = ax - fx;
			double dz = az - fz;
			if (dx * dx + dz * dz > tp2) {
				part.from_x = (float)ax;
				part.from_z = (float)az;
				part.from_yaw = (float)yaw;
			} else {
				part.from_x = (float)fx;
				part.from_z = (float)fz;
				part.from_yaw = part.cur_yaw;
			}
		}
		part.to_x = (float)ax;
		part.to_z = (float)az;
		part.to_yaw = (float)yaw;
	}
}

void MoversNative::demolisher_retain_units(const PackedInt32Array &p_active_units) {
	std::unordered_map<int32_t, bool> keep;
	const int32_t *p = p_active_units.ptr();
	for (int64_t i = 0; i < p_active_units.size(); i++) {
		keep[p[i]] = true;
	}
	std::vector<int32_t> new_order;
	new_order.reserve(dem_order.size());
	for (int32_t u : dem_order) {
		if (keep.find(u) == keep.end()) {
			dem_units.erase(u);
		} else {
			new_order.push_back(u);
		}
	}
	dem_order = std::move(new_order);
}

void MoversNative::demolisher_remove_unit(int p_unit) {
	dem_units.erase(p_unit);
	dem_order.erase(std::remove(dem_order.begin(), dem_order.end(), p_unit), dem_order.end());
}

void MoversNative::demolisher_clear() {
	dem_units.clear();
	dem_order.clear();
}

Array MoversNative::demolisher_step_and_pack(double p_t, int p_num_models) {
	std::vector<std::vector<float>> bufs((size_t)std::max(0, p_num_models));
	for (int32_t u : dem_order) {
		auto it = dem_units.find(u);
		if (it == dem_units.end()) {
			continue;
		}
		for (DemPart &part : it->second.parts) {
			double cx = lerp_d(part.from_x, part.to_x, p_t);
			double cz = lerp_d(part.from_z, part.to_z, p_t);
			double cyaw = lerp_angle_d(part.from_yaw, part.to_yaw, p_t);
			part.cur_x = (float)cx;
			part.cur_z = (float)cz;
			part.cur_yaw = (float)cyaw;
			int mi = part.model_idx;
			if (mi >= 0 && mi < p_num_models) {
				float c = (float)(std::cos(cyaw) * (double)part.scale);
				float s = (float)(std::sin(cyaw) * (double)part.scale);
				std::vector<float> &b = bufs[(size_t)mi];
				size_t off = b.size();
				b.resize(off + 12);
				b[off + 0] = c;
				b[off + 1] = 0.0f;
				b[off + 2] = s;
				b[off + 3] = part.cur_x;
				b[off + 4] = 0.0f;
				b[off + 5] = part.scale;
				b[off + 6] = 0.0f;
				b[off + 7] = 0.0f;
				b[off + 8] = -s;
				b[off + 9] = 0.0f;
				b[off + 10] = c;
				b[off + 11] = part.cur_z;
			}
		}
	}
	Array out;
	out.resize(std::max(0, p_num_models));
	for (int m = 0; m < p_num_models; m++) {
		PackedFloat32Array pf;
		const std::vector<float> &src = bufs[(size_t)m];
		if (!src.empty()) {
			pf.resize((int64_t)src.size());
			std::memcpy(pf.ptrw(), src.data(), src.size() * sizeof(float));
		}
		out[m] = pf;
	}
	return out;
}

Array MoversNative::demolisher_parts_of(int p_unit) const {
	Array out;
	auto it = dem_units.find(p_unit);
	if (it == dem_units.end()) {
		return out;
	}
	const std::vector<DemPart> &parts = it->second.parts;
	out.resize((int64_t)parts.size());
	for (size_t i = 0; i < parts.size(); i++) {
		const DemPart &p = parts[i];
		Array row;
		row.resize(3);
		row[0] = p.model_idx;
		row[1] = Vector3(p.cur_x, 0.0f, p.cur_z);
		row[2] = (double)p.cur_yaw;
		out[(int64_t)i] = row;
	}
	return out;
}

// ============================================================================
// combat.gd health bar MultiMesh packing
// ============================================================================

Array MoversNative::pack_health_bars(const Basis &p_cam_basis, const PackedVector3Array &p_positions,
		const PackedFloat32Array &p_ratios, const Vector2 &p_bar_size, int p_capacity) const {
	int n = std::min((int)p_positions.size(), (int)p_ratios.size());
	int cap = std::max(0, std::max(n, p_capacity));
	PackedFloat32Array back_buf;
	PackedFloat32Array fill_buf;
	back_buf.resize((int64_t)cap * STRIDE);
	fill_buf.resize((int64_t)cap * STRIDE);
	float *bb = back_buf.ptrw();
	float *fb = fill_buf.ptrw();
	if (cap > n) {
		std::memset(bb + (int64_t)n * STRIDE, 0, (size_t)(cap - n) * STRIDE * sizeof(float));
		std::memset(fb + (int64_t)n * STRIDE, 0, (size_t)(cap - n) * STRIDE * sizeof(float));
	}
	if (n > 0) {
		const Vector3 *pos = p_positions.ptr();
		const float *ratios = p_ratios.ptr();
		Basis back_shape = p_cam_basis * Basis::from_scale(Vector3(p_bar_size.x, p_bar_size.y, 1.0f));
		Vector3 right = p_cam_basis.get_column(0).normalized();
		Vector3 toward = p_cam_basis.get_column(2).normalized() * 0.01f;
		float bx00 = back_shape.rows[0].x, bx01 = back_shape.rows[0].y, bx02 = back_shape.rows[0].z;
		float bx10 = back_shape.rows[1].x, bx11 = back_shape.rows[1].y, bx12 = back_shape.rows[1].z;
		float bx20 = back_shape.rows[2].x, bx21 = back_shape.rows[2].y, bx22 = back_shape.rows[2].z;
		float fill_h = p_bar_size.y * 0.7f;

		for (int i = 0; i < n; i++) {
			const Vector3 &at = pos[i];
			float ratio = std::clamp(ratios[i], 0.0f, 1.0f);
			float *bo = bb + (int64_t)i * STRIDE;
			bo[0] = bx00; bo[1] = bx01; bo[2] = bx02; bo[3] = at.x;
			bo[4] = bx10; bo[5] = bx11; bo[6] = bx12; bo[7] = at.y;
			bo[8] = bx20; bo[9] = bx21; bo[10] = bx22; bo[11] = at.z;
			bo[12] = 0.05f; bo[13] = 0.05f; bo[14] = 0.05f; bo[15] = 0.8f;

			float w = std::max(p_bar_size.x * ratio, 0.001f);
			Vector3 centre = at - right * ((p_bar_size.x - w) * 0.5f) + toward;
			Basis fill_shape = p_cam_basis * Basis::from_scale(Vector3(w, fill_h, 1.0f));
			float *fo = fb + (int64_t)i * STRIDE;
			fo[0] = fill_shape.rows[0].x; fo[1] = fill_shape.rows[0].y; fo[2] = fill_shape.rows[0].z; fo[3] = centre.x;
			fo[4] = fill_shape.rows[1].x; fo[5] = fill_shape.rows[1].y; fo[6] = fill_shape.rows[1].z; fo[7] = centre.y;
			fo[8] = fill_shape.rows[2].x; fo[9] = fill_shape.rows[2].y; fo[10] = fill_shape.rows[2].z; fo[11] = centre.z;
			fo[12] = 0.9f + (0.3f - 0.9f) * ratio;
			fo[13] = 0.2f + (0.85f - 0.2f) * ratio;
			fo[14] = 0.15f + (0.25f - 0.15f) * ratio;
			fo[15] = 1.0f;
		}
	}
	Array out;
	out.push_back(back_buf);
	out.push_back(fill_buf);
	return out;
}

// Factorio's pip is 7 pixels at 32 pixels a tile (core utility-sprites, health_bar_*_pip), and a bar has as many as fit
// into the entity's selection box, counted down (measured in its pictures: 22 on 5 tiles, 18 on 4, 13 on 3, 9 on 2, 7 on
// 1.6), filled as far as whole pips go (a quarter of 22, 18, 13, 9 and 7: 5, 4, 3, 2 and 1).
static const float PIP_TILES = 7.0f / 32.0f;

// The camera's axes, and `down`: down the picture along the ground, towards the camera, or towards its foot when it looks
// straight down.
struct BarAxes {
	Vector3 right, up, back, down;
	explicit BarAxes(const Basis &b) :
			right(b.get_column(0).normalized()), up(b.get_column(1).normalized()), back(b.get_column(2).normalized()) {
		down = Vector3(back.x - up.x, 0.0f, back.z - up.z);
		down = down.length_squared() > 1e-6f ? down.normalized() : Vector3(0, 0, 1);
	}
};

static void write_pips(float *o, const BarAxes &a, const Vector3 &foot, float rx, float rz, float width, int row, float ratio, bool shield) {
	float reach = rz < 0.0f ? rx : std::fabs(a.down.x) * rx + std::fabs(a.down.z) * rz;
	int pips = std::max(1, (int)std::floor(width / PIP_TILES + 1e-3f));
	ratio = std::clamp(ratio, 0.0f, 1.0f);
	// (What still lives shows a pip.)
	int filled = std::clamp((int)std::floor(ratio * pips + 1e-3f), shield ? 0 : 1, pips);
	float colour = shield ? 3.0f : (ratio < 1.0f / 3.0f ? 0.0f : (ratio < 2.0f / 3.0f ? 1.0f : 2.0f));
	float wide = pips * PIP_TILES;
	// From the selection box's left edge, its top at the box's lower edge.
	Vector3 at = foot + a.down * reach + a.right * ((wide - width) * 0.5f) - a.up * (PIP_TILES * (0.5f + row));
	o[0] = a.right.x * wide; o[1] = a.up.x * PIP_TILES; o[2] = a.back.x; o[3] = at.x;
	o[4] = a.right.y * wide; o[5] = a.up.y * PIP_TILES; o[6] = a.back.y; o[7] = at.y;
	o[8] = a.right.z * wide; o[9] = a.up.z * PIP_TILES; o[10] = a.back.z; o[11] = at.z;
	o[12] = (float)pips;
	o[13] = (float)filled;
	o[14] = colour;
}

PackedInt64Array MoversNative::bars_heard(const Dictionary &p_health, const Dictionary &p_shields, int p_most, int p_again) {
	bars.clear();
	std::unordered_map<int64_t, BarPlace> kept;
	PackedInt64Array ask;
	std::vector<int64_t> known, unknown;
	auto met = [&](int64_t unit) {
		if (kept.find(unit) != kept.end()) {
			return;
		}
		auto it = bar_places.find(unit);
		if (it == bar_places.end()) {
			unknown.push_back(unit);
			return;
		}
		kept[unit] = it->second;
		if (it->second.moving) {
			ask.push_back(unit);
		} else {
			known.push_back(unit);
		}
	};
	Array units = p_health.keys();
	for (int64_t i = 0; i < units.size(); i++) {
		Bar b;
		b.unit = (int64_t)units[i];
		b.ratio = (float)(double)p_health[units[i]];
		bars.push_back(b);
		met(b.unit);
	}
	units = p_shields.keys();
	for (int64_t i = 0; i < units.size(); i++) {
		Bar b;
		b.unit = (int64_t)units[i];
		b.ratio = (float)(double)p_shields[units[i]];
		b.shield = true;
		b.row = p_health.has(units[i]) ? 1 : 0;
		bars.push_back(b);
		if (b.row == 0) {
			met(b.unit);
		}
	}
	bar_places.swap(kept);
	// (In turn, so that one that can't be placed doesn't keep the others waiting.)
	size_t take = std::min(unknown.size(), (size_t)std::max(p_most, 0));
	for (size_t i = 0; i < take; i++) {
		ask.push_back(unknown[(bars_next_unknown + i) % unknown.size()]);
	}
	bars_next_unknown = unknown.empty() ? 0 : (bars_next_unknown + take) % unknown.size();
	take = std::min(known.size(), (size_t)std::max(p_again, 0));
	for (size_t i = 0; i < take; i++) {
		ask.push_back(known[(bars_next_known + i) % known.size()]);
	}
	bars_next_known = known.empty() ? 0 : (bars_next_known + take) % known.size();
	bars_dirty = true;
	return ask;
}

void MoversNative::bars_place(int64_t p_unit, const Vector3 &p_foot, const Vector3 &p_dims) {
	bars_dirty = true;
	if (p_dims.z <= 0.0f) {
		bar_places.erase(p_unit);
		return;
	}
	BarPlace &b = bar_places[p_unit];
	b.foot = p_foot;
	b.dims = p_dims;
	b.moving = false;
}

void MoversNative::bars_moving(int64_t p_unit) {
	bar_places[p_unit].moving = true;
}

void MoversNative::bars_remove(int64_t p_unit) {
	bar_places.erase(p_unit);
	bars_dirty = true;
}

void MoversNative::bars_clear() {
	bar_places.clear();
	bars.clear();
	bars_next_known = 0;
	bars_next_unknown = 0;
	bars_dirty = true;
}

int MoversNative::bars_count() {
	int n = 0;
	for (const Bar &b : bars) {
		auto it = bar_places.find(b.unit);
		n += it != bar_places.end() && !it->second.moving ? 1 : 0;
	}
	return n;
}

PackedFloat32Array MoversNative::bars_pack(const Basis &p_cam_basis, int p_capacity) {
	const int stride = 16;
	int cap = std::max(p_capacity, 0);
	PackedFloat32Array out;
	out.resize((int64_t)cap * stride);
	float *w = out.ptrw();
	std::memset(w, 0, (size_t)cap * stride * sizeof(float));
	BarAxes a(p_cam_basis);
	int n = 0;
	for (const Bar &b : bars) {
		auto it = bar_places.find(b.unit);
		if (it == bar_places.end() || it->second.moving || n >= cap) {
			continue;
		}
		const BarPlace &p = it->second;
		write_pips(w + (int64_t)n * stride, a, p.foot, p.dims.x, p.dims.y, p.dims.z, b.row, b.ratio, b.shield);
		n++;
	}
	bars_dirty = false;
	return out;
}

PackedFloat32Array MoversNative::pack_health_pips(const Basis &p_cam_basis, const PackedVector3Array &p_feet, const PackedInt32Array &p_slots,
		const PackedFloat32Array &p_dims, const PackedFloat32Array &p_ratios, const PackedByteArray &p_kinds, int p_capacity) const {
	const int stride = 16;
	int64_t n = std::min(std::min((int64_t)p_feet.size(), (int64_t)p_slots.size()), (int64_t)p_dims.size() / 4);
	n = std::min(n, std::min((int64_t)p_ratios.size(), (int64_t)p_kinds.size()));
	int64_t cap = std::max(p_capacity, 0);
	n = std::min(n, cap);
	PackedFloat32Array out;
	out.resize(cap * stride);
	float *w = out.ptrw();
	std::memset(w, 0, (size_t)cap * stride * sizeof(float));
	BarAxes a(p_cam_basis);
	const Vector3 *feet = p_feet.ptr();
	const int32_t *slots = p_slots.ptr();
	const float *dims = p_dims.ptr();
	const float *ratios = p_ratios.ptr();
	const uint8_t *kinds = p_kinds.ptr();
	for (int64_t i = 0; i < n; i++) {
		if (slots[i] < -1) {
			continue;  // gone: an instance without size
		}
		const float *d = dims + i * 4;
		write_pips(w + i * stride, a, slots[i] >= 0 ? rec_position(slots[i]) : feet[i], d[0], d[1], d[2], (int)d[3], ratios[i], kinds[i] == 1);
	}
	return out;
}

// A repeatable 0..1 for card `k` of a sticker.
static float sticker_rand(float seed, int k, float salt) {
	double v = std::sin((double)seed * 12.9898 + k * 78.233 + salt * 37.719) * 43758.5453;
	return (float)(v - std::floor(v));
}

PackedFloat32Array MoversNative::pack_stickers(const PackedVector3Array &p_feet, const PackedInt32Array &p_slots,
		const PackedFloat32Array &p_owners, const PackedInt32Array &p_counts, const Vector3 &p_eye, const Vector2 &p_size,
		const Color &p_tint, int p_frames, double p_frame, double p_elapsed, int p_capacity) const {
	const int stride = 20;
	int64_t owners = std::min(std::min((int64_t)p_feet.size(), (int64_t)p_slots.size()),
			std::min((int64_t)p_owners.size() / 6, (int64_t)p_counts.size()));
	const Vector3 *feet = p_feet.ptr();
	const int32_t *slots = p_slots.ptr();
	const float *own = p_owners.ptr();
	const int32_t *counts = p_counts.ptr();
	int cap = std::max(p_capacity, 0);
	PackedFloat32Array out;
	out.resize((int64_t)cap * stride);
	float *w = out.ptrw();
	std::memset(w, 0, (size_t)cap * stride * sizeof(float));
	int frames = std::max(p_frames, 1);
	int at = 0;
	for (int64_t i = 0; i < owners; i++) {
		const float *s = own + i * 6;
		if (slots[i] < -1 || p_elapsed > s[4]) {
			at += counts[i];  // (instances without size)
			continue;
		}
		Vector3 foot = slots[i] >= 0 ? rec_position(slots[i]) : feet[i];
		// On the side the camera sees, not inside the body.
		foot += (p_eye - foot).normalized() * s[5];
		for (int k = 0; k < counts[i]; k++, at++) {
			if (at >= cap) {
				return out;
			}
			float *o = w + (int64_t)at * stride;
			// (A lone card sits in the middle.)
			float turn = sticker_rand(s[3], k, 1.0f) * (float)TAU_D;
			float out_by = counts[i] > 1 ? std::sqrt(sticker_rand(s[3], k, 2.0f)) * s[0] : 0.0f;
			float high = counts[i] > 1 ? sticker_rand(s[3], k, 3.0f) : 0.5f;
			o[0] = p_size.x;
			o[5] = p_size.y;
			o[10] = 1.0f;
			o[3] = foot.x + std::cos(turn) * out_by;
			o[7] = foot.y + s[1] + (s[2] - s[1]) * high;
			o[11] = foot.z + std::sin(turn) * out_by;
			o[12] = p_tint.r;
			o[13] = p_tint.g;
			o[14] = p_tint.b;
			o[15] = p_tint.a;
			double frame = p_frame + sticker_rand(s[3], k, 4.0f) * frames;
			o[16] = (float)std::floor(frame - std::floor(frame / frames) * frames);
		}
	}
	return out;
}

void MoversNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("bars_heard", "health", "shields", "most", "again"), &MoversNative::bars_heard);
	ClassDB::bind_method(D_METHOD("bars_place", "unit", "foot", "dims"), &MoversNative::bars_place);
	ClassDB::bind_method(D_METHOD("bars_moving", "unit"), &MoversNative::bars_moving);
	ClassDB::bind_method(D_METHOD("bars_remove", "unit"), &MoversNative::bars_remove);
	ClassDB::bind_method(D_METHOD("bars_clear"), &MoversNative::bars_clear);
	ClassDB::bind_method(D_METHOD("bars_count"), &MoversNative::bars_count);
	ClassDB::bind_method(D_METHOD("bars_changed"), &MoversNative::bars_changed);
	ClassDB::bind_method(D_METHOD("bars_pack", "cam_basis", "capacity"), &MoversNative::bars_pack);
	ClassDB::bind_method(D_METHOD("pack_health_pips", "cam_basis", "feet", "slots", "dims", "ratios", "kinds", "capacity"), &MoversNative::pack_health_pips);
	ClassDB::bind_method(D_METHOD("pack_stickers", "feet", "slots", "owners", "counts", "eye", "size", "tint", "frames", "frame", "elapsed", "capacity"), &MoversNative::pack_stickers);
	ClassDB::bind_method(D_METHOD("cargo_dropped", "data", "slots", "live", "c_even", "c_odd"), &MoversNative::cargo_dropped);
	ClassDB::bind_method(D_METHOD("write_xforms", "data", "slots", "count", "buf", "c_even", "c_odd", "inv_rate", "mode"), &MoversNative::write_xforms);
	ClassDB::bind_method(D_METHOD("skipped"), &MoversNative::skipped);
	ClassDB::bind_method(D_METHOD("positions", "data", "slots", "count", "c_even", "c_odd", "rate"), &MoversNative::positions);
	ClassDB::bind_method(D_METHOD("any_active", "data", "slots", "count", "c_even", "c_odd", "inv_rate"), &MoversNative::any_active);
	ClassDB::bind_method(D_METHOD("set_rail_params", "ramp_length", "elevation", "elevated_track", "cell", "chunk"), &MoversNative::set_rail_params);
	ClassDB::bind_method(D_METHOD("set_rail_chunk", "coord", "cells", "entries"), &MoversNative::set_rail_chunk);
	ClassDB::bind_method(D_METHOD("clear_rail_chunk", "coord"), &MoversNative::clear_rail_chunk);
	ClassDB::bind_method(D_METHOD("clear_rails"), &MoversNative::clear_rails);
	ClassDB::bind_method(D_METHOD("rail_chunk_count"), &MoversNative::rail_chunk_count);
	ClassDB::bind_method(D_METHOD("rail_chunks_for", "points"), &MoversNative::rail_chunks_for);
	ClassDB::bind_method(D_METHOD("rail_heights", "points", "was"), &MoversNative::rail_heights);
	ClassDB::bind_method(D_METHOD("xform_of", "data", "slot", "c_even", "c_odd", "inv_rate"), &MoversNative::xform_of);
	ClassDB::bind_method(D_METHOD("mv_unpack", "list", "deltas"), &MoversNative::mv_unpack);
	ClassDB::bind_method(D_METHOD("rb_units", "list", "stride"), &MoversNative::rb_units);

	ClassDB::bind_method(D_METHOD("rec_alloc"), &MoversNative::rec_alloc);
	ClassDB::bind_method(D_METHOD("rec_reserve", "n"), &MoversNative::rec_reserve);
	ClassDB::bind_method(D_METHOD("rec_release", "slot"), &MoversNative::rec_release);
	ClassDB::bind_method(D_METHOD("rec_set_flag", "slot", "flag", "on"), &MoversNative::rec_set_flag);
	ClassDB::bind_method(D_METHOD("rec_write", "slot", "spots", "ticks", "flags", "height", "walked", "loop", "now", "lag0", "gap0", "gap_goal", "key_gap", "ease", "yaw0", "yaw_goal", "c0", "c1", "k0", "k1", "k2", "ext"), &MoversNative::rec_write);
	ClassDB::bind_method(D_METHOD("rec_write_sim", "slot", "start", "end1", "end2", "err", "t_start", "t_arr1", "t_arr2", "flags", "height", "now", "yaw0", "leg1_yaw", "leg2_yaw", "c0", "c1", "bob_phase", "orbit_radius", "orbit_rate", "orbit_phase", "blend_decay", "hover_still_ticks", "speed_tpt"), &MoversNative::rec_write_sim);
	ClassDB::bind_method(D_METHOD("rec_frame", "clock_tick", "ticks_a_second", "delta"), &MoversNative::rec_frame);
	ClassDB::bind_method(D_METHOD("rec_upload_bytes"), &MoversNative::rec_upload_bytes);
	ClassDB::bind_method(D_METHOD("rec_is_data_stale"), &MoversNative::rec_is_data_stale);
	ClassDB::bind_method(D_METHOD("rec_get_data"), &MoversNative::rec_get_data);
	ClassDB::bind_method(D_METHOD("rec_set_data", "data"), &MoversNative::rec_set_data);
	ClassDB::bind_method(D_METHOD("rec_get_rows"), &MoversNative::rec_get_rows);
	ClassDB::bind_method(D_METHOD("rec_get_used"), &MoversNative::rec_get_used);
	ClassDB::bind_method(D_METHOD("rec_get_live"), &MoversNative::rec_get_live);
	ClassDB::bind_method(D_METHOD("rec_get_epoch"), &MoversNative::rec_get_epoch);
	ClassDB::bind_method(D_METHOD("rec_get_tick"), &MoversNative::rec_get_tick);
	ClassDB::bind_method(D_METHOD("rec_get_rate"), &MoversNative::rec_get_rate);
	ClassDB::bind_method(D_METHOD("rec_get_seconds"), &MoversNative::rec_get_seconds);
	ClassDB::bind_method(D_METHOD("rec_get_dirty"), &MoversNative::rec_get_dirty);
	ClassDB::bind_method(D_METHOD("rec_clear_dirty"), &MoversNative::rec_clear_dirty);
	ClassDB::bind_method(D_METHOD("rec_clocks"), &MoversNative::rec_clocks);
	ClassDB::bind_method(D_METHOD("rec_last_tick", "slot"), &MoversNative::rec_last_tick);
	ClassDB::bind_method(D_METHOD("rec_lag_at", "slot", "t"), &MoversNative::rec_lag_at);
	ClassDB::bind_method(D_METHOD("rec_yaw_at", "slot", "t"), &MoversNative::rec_yaw_at);
	ClassDB::bind_method(D_METHOD("rec_robot_carry", "slot"), &MoversNative::rec_robot_carry);
	ClassDB::bind_method(D_METHOD("rec_position", "slot"), &MoversNative::rec_position);
	ClassDB::bind_method(D_METHOD("rec_state", "slot"), &MoversNative::rec_state);
	ClassDB::bind_method(D_METHOD("rec_flags", "slot"), &MoversNative::rec_flags);

	ClassDB::bind_method(D_METHOD("store_any_active", "slots", "count", "c_even", "c_odd", "inv_rate"), &MoversNative::store_any_active);
	ClassDB::bind_method(D_METHOD("store_write_xforms", "slots", "count", "buf", "c_even", "c_odd", "inv_rate", "mode"), &MoversNative::store_write_xforms);
	ClassDB::bind_method(D_METHOD("store_positions", "slots", "count", "c_even", "c_odd", "rate"), &MoversNative::store_positions);
	ClassDB::bind_method(D_METHOD("store_find_sim_leg2_dropped", "slots", "count", "c_even", "c_odd"), &MoversNative::store_find_sim_leg2_dropped);

	ClassDB::bind_method(D_METHOD("mv_register", "unit", "proto_id", "fixed_x", "fixed_y", "last_orient", "oriented", "slot", "rec_flags", "height", "kind", "to_tick", "yaw_goal", "key_gap", "lag", "walked", "fogged", "recorded", "is_bot", "is_creature", "ticks", "spots", "target", "from", "cell_x", "cell_z"), &MoversNative::mv_register);
	ClassDB::bind_method(D_METHOD("mv_unregister", "unit"), &MoversNative::mv_unregister);
	ClassDB::bind_method(D_METHOD("mv_clear"), &MoversNative::mv_clear);
	ClassDB::bind_method(D_METHOD("mv_set_fogged", "unit", "fogged"), &MoversNative::mv_set_fogged);
	ClassDB::bind_method(D_METHOD("mv_set_slot", "unit", "slot", "rec_flags", "kind"), &MoversNative::mv_set_slot);
	ClassDB::bind_method(D_METHOD("mv_get_to_tick", "unit"), &MoversNative::mv_get_to_tick);
	ClassDB::bind_method(D_METHOD("mv_set_to_tick", "unit", "v"), &MoversNative::mv_set_to_tick);
	ClassDB::bind_method(D_METHOD("mv_get_yaw_goal", "unit"), &MoversNative::mv_get_yaw_goal);
	ClassDB::bind_method(D_METHOD("mv_set_yaw_goal", "unit", "v"), &MoversNative::mv_set_yaw_goal);
	ClassDB::bind_method(D_METHOD("mv_get_target", "unit"), &MoversNative::mv_get_target);
	ClassDB::bind_method(D_METHOD("mv_set_target", "unit", "v"), &MoversNative::mv_set_target);
	ClassDB::bind_method(D_METHOD("mv_get_from", "unit"), &MoversNative::mv_get_from);
	ClassDB::bind_method(D_METHOD("mv_get_fixed", "unit"), &MoversNative::mv_get_fixed);
	ClassDB::bind_method(D_METHOD("mv_get_last_orient", "unit"), &MoversNative::mv_get_last_orient);
	ClassDB::bind_method(D_METHOD("mv_get_oriented", "unit"), &MoversNative::mv_get_oriented);
	ClassDB::bind_method(D_METHOD("mv_get_lag", "unit"), &MoversNative::mv_get_lag);
	ClassDB::bind_method(D_METHOD("mv_get_walked", "unit"), &MoversNative::mv_get_walked);
	ClassDB::bind_method(D_METHOD("mv_get_key_gap", "unit"), &MoversNative::mv_get_key_gap);
	ClassDB::bind_method(D_METHOD("mv_get_ticks", "unit"), &MoversNative::mv_get_ticks);
	ClassDB::bind_method(D_METHOD("mv_get_spots", "unit"), &MoversNative::mv_get_spots);
	ClassDB::bind_method(D_METHOD("mv_was_seen", "unit"), &MoversNative::mv_was_seen);
	ClassDB::bind_method(D_METHOD("mv_speed_of", "unit"), &MoversNative::mv_speed_of);
	ClassDB::bind_method(D_METHOD("mv_end_frame", "missing_frames"), &MoversNative::mv_end_frame);
	ClassDB::bind_method(D_METHOD("mv_ingest", "list", "deltas", "puppet_unit", "tick", "stale_gap", "now", "clock_gap", "gap_goal", "ease", "delay_sends", "teleport", "train_speed", "still_ticks", "grid_size", "fogging", "store"), &MoversNative::mv_ingest);

	ClassDB::bind_method(D_METHOD("robot_write_identity", "slots", "count", "buf"), &MoversNative::robot_write_identity);
	ClassDB::bind_method(D_METHOD("robot_hinge_radius", "verts", "pivot"), &MoversNative::robot_hinge_radius);
	ClassDB::bind_method(D_METHOD("robot_step_sparks", "store", "data", "slots", "hidden", "timers", "count", "step", "spark_every", "work_still", "now_tick", "inv_rate", "seed"), &MoversNative::robot_step_sparks);
	ClassDB::bind_method(D_METHOD("robot_step_charge_sparks", "store", "data", "slots", "charging", "hidden", "timers", "count", "step", "charge_every", "seed"), &MoversNative::robot_step_charge_sparks);
	ClassDB::bind_method(D_METHOD("step_docking_batch", "in", "delta", "arc_lift", "end_scale"), &MoversNative::step_docking_batch);

	ClassDB::bind_method(D_METHOD("pack_robot_items_batch", "store", "data", "slots", "count", "yz", "kp", "write_custom", "buf", "c_even", "c_odd", "inv_rate", "drop_ages", "drop_starts", "drop_end_ys", "drop_yaws", "drop_scales", "drop_dur", "drop_spin"), &MoversNative::pack_robot_items_batch);
	ClassDB::bind_method(D_METHOD("pack_robot_item_drops", "buf", "offset_count", "drop_ages", "drop_starts", "drop_end_ys", "drop_yaws", "drop_scales", "drop_dur", "drop_spin"), &MoversNative::pack_robot_item_drops);
	ClassDB::bind_method(D_METHOD("robot_batch_bounds", "buf", "total", "kind_pad"), &MoversNative::robot_batch_bounds);

	ClassDB::bind_method(D_METHOD("pack_creature_walkers_identity", "slots", "count", "cell_x", "cell_y", "live_cell", "buf"), &MoversNative::pack_creature_walkers_identity);
	ClassDB::bind_method(D_METHOD("combine_creature_layer_buf", "walkers_buf", "walkers_count", "posed_buf", "instance_count"), &MoversNative::combine_creature_layer_buf);
	ClassDB::bind_method(D_METHOD("pad_mm_buffer", "buf", "instance_count", "stride"), &MoversNative::pad_mm_buffer);
	ClassDB::bind_method(D_METHOD("register_creature_pose", "name", "at", "to", "turn", "scale"), &MoversNative::register_creature_pose);
	ClassDB::bind_method(D_METHOD("clear_creature_poses"), &MoversNative::clear_creature_poses);
	ClassDB::bind_method(D_METHOD("creature_posed_body", "xf", "pose_model", "amount", "scale"), &MoversNative::creature_posed_body);
	ClassDB::bind_method(D_METHOD("creature_pack_corpses_and_puddles", "xforms", "born", "life", "model_idx", "puddle_idx", "sizes", "lifts", "num_models", "num_puddles", "clock", "corpse_sink"), &MoversNative::creature_pack_corpses_and_puddles);

	ClassDB::bind_method(D_METHOD("demolisher_sync_unit", "unit", "protos", "positions", "orients", "model_indices", "scales", "head_lead", "teleport"), &MoversNative::demolisher_sync_unit);
	ClassDB::bind_method(D_METHOD("demolisher_retain_units", "active_units"), &MoversNative::demolisher_retain_units);
	ClassDB::bind_method(D_METHOD("demolisher_remove_unit", "unit"), &MoversNative::demolisher_remove_unit);
	ClassDB::bind_method(D_METHOD("demolisher_clear"), &MoversNative::demolisher_clear);
	ClassDB::bind_method(D_METHOD("demolisher_count"), &MoversNative::demolisher_count);
	ClassDB::bind_method(D_METHOD("demolisher_step_and_pack", "t", "num_models"), &MoversNative::demolisher_step_and_pack);
	ClassDB::bind_method(D_METHOD("demolisher_parts_of", "unit"), &MoversNative::demolisher_parts_of);

	ClassDB::bind_method(D_METHOD("pack_health_bars", "cam_basis", "positions", "ratios", "bar_size", "capacity"), &MoversNative::pack_health_bars);
}
