// SPDX-License-Identifier: GPL-3.0-or-later
#include "cinematic_camera_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace godot {

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kTau = 6.28318530717958647692;
constexpr uint32_t kAvifHasIndex = 0x10;
constexpr uint32_t kAviifKeyframe = 0x10;

double wrap_angle_diff(double p_angle) {
	if (!std::isfinite(p_angle)) {
		return 0.0;
	}
	double v = std::fmod(p_angle + kPi, kTau);
	if (v < 0.0) {
		v += kTau;
	}
	return v - kPi;
}

double lerp_angle_d(double p_from, double p_to, double p_weight) {
	double diff = wrap_angle_diff(p_to - p_from);
	return p_from + diff * p_weight;
}

double yaw_of_dir(const Vector3 &p_dir) {
	return std::atan2(-(double)p_dir.x, -(double)p_dir.z);
}

void write_fourcc(uint8_t *p_dst, size_t &p_off, const char *p_cc) {
	p_dst[p_off++] = (uint8_t)p_cc[0];
	p_dst[p_off++] = (uint8_t)p_cc[1];
	p_dst[p_off++] = (uint8_t)p_cc[2];
	p_dst[p_off++] = (uint8_t)p_cc[3];
}

void write_u16(uint8_t *p_dst, size_t &p_off, uint16_t p_v) {
	p_dst[p_off++] = (uint8_t)(p_v & 0xFFu);
	p_dst[p_off++] = (uint8_t)((p_v >> 8) & 0xFFu);
}

void write_u32(uint8_t *p_dst, size_t &p_off, uint32_t p_v) {
	p_dst[p_off++] = (uint8_t)(p_v & 0xFFu);
	p_dst[p_off++] = (uint8_t)((p_v >> 8) & 0xFFu);
	p_dst[p_off++] = (uint8_t)((p_v >> 16) & 0xFFu);
	p_dst[p_off++] = (uint8_t)((p_v >> 24) & 0xFFu);
}

} // namespace

// --- AVI 1.0 MJPEG container helpers ---

PackedByteArray CinematicCameraNative::avi_header_bytes(int p_width, int p_height, int p_fps) const {
	const int w = std::clamp(p_width, 1, 16384);
	const int h = std::clamp(p_height, 1, 16384);
	const int fps = std::max(p_fps, 1);

	const uint32_t strl_size = 4u + (8u + 56u) + (8u + 40u);
	const uint32_t hdrl_size = 4u + (8u + 56u) + (8u + strl_size);
	// Exact 224-byte header matching avi_writer.gd up to "movi" fourcc (movi_at = 220).
	PackedByteArray buf;
	buf.resize(224);
	uint8_t *dst = buf.ptrw();
	size_t off = 0;

	write_fourcc(dst, off, "RIFF");
	write_u32(dst, off, 0);
	write_fourcc(dst, off, "AVI ");

	write_fourcc(dst, off, "LIST");
	write_u32(dst, off, hdrl_size);
	write_fourcc(dst, off, "hdrl");

	write_fourcc(dst, off, "avih");
	write_u32(dst, off, 56u);
	write_u32(dst, off, (uint32_t)(1000000.0 / (double)fps));
	write_u32(dst, off, 0u);
	write_u32(dst, off, 0u);
	write_u32(dst, off, kAvifHasIndex);
	write_u32(dst, off, 0u);
	write_u32(dst, off, 0u);
	write_u32(dst, off, 1u);
	write_u32(dst, off, 0u);
	write_u32(dst, off, (uint32_t)w);
	write_u32(dst, off, (uint32_t)h);
	for (int i = 0; i < 4; i++) {
		write_u32(dst, off, 0u);
	}

	write_fourcc(dst, off, "LIST");
	write_u32(dst, off, strl_size);
	write_fourcc(dst, off, "strl");

	write_fourcc(dst, off, "strh");
	write_u32(dst, off, 56u);
	write_fourcc(dst, off, "vids");
	write_fourcc(dst, off, "MJPG");
	write_u32(dst, off, 0u);
	write_u16(dst, off, 0u);
	write_u16(dst, off, 0u);
	write_u32(dst, off, 0u);
	write_u32(dst, off, 1u);
	write_u32(dst, off, (uint32_t)fps);
	write_u32(dst, off, 0u);
	write_u32(dst, off, 0u);
	write_u32(dst, off, 0u);
	write_u32(dst, off, 0xFFFFFFFFu);
	write_u32(dst, off, 0u);
	write_u16(dst, off, 0u);
	write_u16(dst, off, 0u);
	write_u16(dst, off, (uint16_t)w);
	write_u16(dst, off, (uint16_t)h);

	write_fourcc(dst, off, "strf");
	write_u32(dst, off, 40u);
	write_u32(dst, off, 40u);
	write_u32(dst, off, (uint32_t)w);
	write_u32(dst, off, (uint32_t)h);
	write_u16(dst, off, 1u);
	write_u16(dst, off, 24u);
	write_fourcc(dst, off, "MJPG");
	write_u32(dst, off, (uint32_t)w * (uint32_t)h * 3u);
	for (int i = 0; i < 4; i++) {
		write_u32(dst, off, 0u);
	}

	write_fourcc(dst, off, "LIST");
	write_u32(dst, off, 0u);
	write_fourcc(dst, off, "movi");

	return buf;
}

PackedByteArray CinematicCameraNative::avi_frame_chunk(const PackedByteArray &p_jpeg) const {
	const int64_t jsz = p_jpeg.size();
	if (jsz < 0 || jsz > (1LL << 29)) {
		return PackedByteArray();
	}
	const int64_t pad = (jsz & 1LL) ? 1LL : 0LL;
	PackedByteArray out;
	if (out.resize(8 + jsz + pad) != OK) {
		return PackedByteArray();
	}
	uint8_t *dst = out.ptrw();
	size_t off = 0;
	write_fourcc(dst, off, "00dc");
	write_u32(dst, off, (uint32_t)jsz);
	if (jsz > 0) {
		std::memcpy(dst + off, p_jpeg.ptr(), (size_t)jsz);
	}
	if (pad > 0) {
		dst[8 + jsz] = 0;
	}
	return out;
}

PackedByteArray CinematicCameraNative::avi_idx1_bytes(const PackedInt32Array &p_index_pairs) const {
	const int64_t count = p_index_pairs.size();
	const int64_t frames = count / 2;
	if (frames <= 0 || frames > (1LL << 24)) {
		return PackedByteArray();
	}
	PackedByteArray out;
	if (out.resize(8 + frames * 16) != OK) {
		return PackedByteArray();
	}
	uint8_t *dst = out.ptrw();
	size_t off = 0;
	write_fourcc(dst, off, "idx1");
	write_u32(dst, off, (uint32_t)(frames * 16));
	const int32_t *idx = p_index_pairs.ptr();
	for (int64_t i = 0; i < frames; i++) {
		write_fourcc(dst, off, "00dc");
		write_u32(dst, off, kAviifKeyframe);
		write_u32(dst, off, (uint32_t)idx[i * 2]);
		write_u32(dst, off, (uint32_t)idx[i * 2 + 1]);
	}
	return out;
}

// --- Smoothing / spring / look-at math ---

double CinematicCameraNative::smooth_blend(double p_rate, double p_delta) const {
	if (!std::isfinite(p_rate) || !std::isfinite(p_delta)) {
		return 0.0;
	}
	return 1.0 - std::exp(-p_rate * p_delta);
}

double CinematicCameraNative::smooth_ease_in_out(double p_t) const {
	if (!std::isfinite(p_t)) {
		return 0.0;
	}
	const double t = std::clamp(p_t, 0.0, 1.0);
	return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

double CinematicCameraNative::smooth_ramp_distance(double p_t, double p_speed, double p_ramp) const {
	if (!std::isfinite(p_t) || !std::isfinite(p_speed) || !std::isfinite(p_ramp) || p_t <= 0.0) {
		return 0.0;
	}
	if (p_ramp <= 0.0) {
		return p_speed * p_t;
	}
	if (p_t < p_ramp) {
		const double x = p_t / p_ramp;
		return p_speed * p_ramp * (x * x * x - x * x * x * x * 0.5);
	}
	return p_speed * (p_ramp * 0.5 + (p_t - p_ramp));
}

Vector2 CinematicCameraNative::smooth_ramped_move(double p_t, double p_length, double p_speed, double p_ramp) const {
	if (!std::isfinite(p_t) || !std::isfinite(p_length) || !std::isfinite(p_speed) || !std::isfinite(p_ramp)) {
		return Vector2();
	}
	const double speed = std::max(p_speed, 0.001);
	const double ramp = std::min(p_ramp, p_length / speed);
	const double total = p_length / speed + ramp;
	if (p_t >= total) {
		return Vector2((real_t)p_length, (real_t)total);
	}
	if (p_t <= total * 0.5) {
		return Vector2((real_t)smooth_ramp_distance(p_t, speed, ramp), (real_t)total);
	}
	return Vector2((real_t)(p_length - smooth_ramp_distance(total - p_t, speed, ramp)), (real_t)total);
}

Array CinematicCameraNative::spring_step(const Vector3 &p_value, const Vector3 &p_velocity, bool p_started,
		const Vector3 &p_goal, double p_omega, double p_delta) const {
	Array out;
	if (!p_goal.is_finite()) {
		out.append(p_value.is_finite() ? p_value : Vector3());
		out.append(Vector3());
		out.append(p_started);
		return out;
	}
	if (!p_started || !p_value.is_finite() || !p_velocity.is_finite() ||
			!std::isfinite(p_omega) || !std::isfinite(p_delta)) {
		out.append(p_goal);
		out.append(Vector3());
		out.append(true);
		return out;
	}
	const double f = 1.0 + 2.0 * p_delta * p_omega;
	const double oo = p_omega * p_omega;
	const double hoo = p_delta * oo;
	const double hhoo = p_delta * hoo;
	const double denom = f + hhoo;
	if (!std::isfinite(denom) || std::abs(denom) < 1e-12) {
		out.append(p_value);
		out.append(p_velocity);
		out.append(true);
		return out;
	}
	const double det = 1.0 / denom;
	const Vector3 x = (p_value * (real_t)f + p_velocity * (real_t)p_delta + p_goal * (real_t)hhoo) * (real_t)det;
	const Vector3 v = (p_velocity + (p_goal - p_value) * (real_t)hoo) * (real_t)det;
	out.append(x);
	out.append(v);
	out.append(true);
	return out;
}

Array CinematicCameraNative::pose_look_at(const Vector3 &p_pos, const Vector3 &p_at) const {
	Array out;
	if (!p_pos.is_finite() || !p_at.is_finite()) {
		return out;
	}
	Vector3 d = p_at - p_pos;
	const double len = d.length();
	if (len < 0.001) {
		return out;
	}
	d /= (real_t)len;
	out.append(std::atan2(-(double)d.x, -(double)d.z));
	out.append(std::asin(std::clamp((double)d.y, -1.0, 1.0)));
	return out;
}

// --- Centripetal Catmull-Rom path precomputation & arc-length sampling ---

void CinematicCameraNative::get_ctrl(int p_seg, PathPoint (&r_ctrl)[4]) const {
	const int n = (int)path_points_.size();
	auto mirror_pt = [](const PathPoint &end_pt, const PathPoint &inner_pt) -> PathPoint {
		return PathPoint{
			end_pt.pos * 2.0f - inner_pt.pos,
			end_pt.yaw * 2.0 - inner_pt.yaw,
			end_pt.pitch * 2.0 - inner_pt.pitch,
			end_pt.fov * 2.0 - inner_pt.fov
		};
	};
	const int indices[4] = { p_seg - 1, p_seg, p_seg + 1, p_seg + 2 };
	for (int j = 0; j < 4; j++) {
		const int k = indices[j];
		if (path_loop_) {
			int wrapped = k % n;
			if (wrapped < 0) {
				wrapped += n;
			}
			r_ctrl[j] = path_points_[(size_t)wrapped];
		} else if (k < 0) {
			r_ctrl[j] = mirror_pt(path_points_[0], path_points_[1]);
		} else if (k >= n) {
			r_ctrl[j] = mirror_pt(path_points_[(size_t)(n - 1)], path_points_[(size_t)(n - 2)]);
		} else {
			r_ctrl[j] = path_points_[(size_t)k];
		}
	}
	if (path_loop_) {
		for (int j = 1; j < 4; j++) {
			const double prev = r_ctrl[j - 1].yaw;
			r_ctrl[j].yaw = prev + wrap_angle_diff(r_ctrl[j].yaw - prev);
		}
	}
}

Vector3 CinematicCameraNative::cr_position(const PathPoint (&p_c)[4], double p_u) {
	const Vector3 &p0 = p_c[0].pos;
	const Vector3 &p1 = p_c[1].pos;
	const Vector3 &p2 = p_c[2].pos;
	const Vector3 &p3 = p_c[3].pos;
	const double t0 = 0.0;
	const double t1 = t0 + std::pow(std::max((double)p0.distance_to(p1), 0.0001), 0.5);
	const double t2 = t1 + std::pow(std::max((double)p1.distance_to(p2), 0.0001), 0.5);
	const double t3 = t2 + std::pow(std::max((double)p2.distance_to(p3), 0.0001), 0.5);
	const double t = t1 + (t2 - t1) * p_u;
	const Vector3 a1 = p0 * (real_t)((t1 - t) / (t1 - t0)) + p1 * (real_t)((t - t0) / (t1 - t0));
	const Vector3 a2 = p1 * (real_t)((t2 - t) / (t2 - t1)) + p2 * (real_t)((t - t1) / (t2 - t1));
	const Vector3 a3 = p2 * (real_t)((t3 - t) / (t3 - t2)) + p3 * (real_t)((t - t2) / (t3 - t2));
	const Vector3 b1 = a1 * (real_t)((t2 - t) / (t2 - t0)) + a2 * (real_t)((t - t0) / (t2 - t0));
	const Vector3 b2 = a2 * (real_t)((t3 - t) / (t3 - t1)) + a3 * (real_t)((t - t1) / (t3 - t1));
	return b1 * (real_t)((t2 - t) / (t2 - t1)) + b2 * (real_t)((t - t1) / (t2 - t1));
}

double CinematicCameraNative::cr_scalar(double p_a, double p_b, double p_c, double p_e, double p_u) {
	const double u2 = p_u * p_u;
	const double u3 = u2 * p_u;
	return 0.5 * ((2.0 * p_b) + (-p_a + p_c) * p_u + (2.0 * p_a - 5.0 * p_b + 4.0 * p_c - p_e) * u2 +
			(-p_a + 3.0 * p_b - 3.0 * p_c + p_e) * u3);
}

void CinematicCameraNative::path_clear() {
	path_points_.clear();
	path_lengths_.clear();
	path_keys_.clear();
	path_total_ = 0.0;
	path_loop_ = false;
}

double CinematicCameraNative::path_build(const PackedVector3Array &p_pos, const PackedFloat32Array &p_yaw,
		const PackedFloat32Array &p_pitch, const PackedFloat32Array &p_fov, bool p_loop, int p_samples) {
	path_clear();
	const int n = std::min({ (int)p_pos.size(), (int)p_yaw.size(), (int)p_pitch.size(), (int)p_fov.size() });
	if (n < 2) {
		return 0.0;
	}
	const int samples = std::clamp(p_samples, 2, 512);
	path_loop_ = p_loop && n >= 3;
	path_points_.reserve((size_t)n);
	for (int i = 0; i < n; i++) {
		PathPoint pt;
		pt.pos = p_pos[i].is_finite() ? p_pos[i] : Vector3();
		pt.yaw = std::isfinite((double)p_yaw[i]) ? (double)p_yaw[i] : 0.0;
		pt.pitch = std::isfinite((double)p_pitch[i]) ? (double)p_pitch[i] : 0.0;
		pt.fov = std::isfinite((double)p_fov[i]) ? (double)p_fov[i] : 60.0;
		if (i > 0) {
			const double prev = path_points_[(size_t)(i - 1)].yaw;
			pt.yaw = prev + wrap_angle_diff(pt.yaw - prev);
		}
		path_points_.push_back(pt);
	}
	const int seg_count = path_loop_ ? n : (n - 1);
	path_lengths_.reserve((size_t)(seg_count * samples + 1));
	path_keys_.reserve((size_t)(seg_count * samples + 1));

	bool has_last = false;
	Vector3 last_p;
	PathPoint ctrl[4];
	for (int i = 0; i < seg_count; i++) {
		get_ctrl(i, ctrl);
		const int step_end = samples + (i == seg_count - 1 ? 1 : 0);
		for (int k = 0; k < step_end; k++) {
			const double u = (double)k / (double)samples;
			const Vector3 p = cr_position(ctrl, u);
			if (has_last && p.is_finite()) {
				path_total_ += (double)last_p.distance_to(p);
			}
			last_p = p;
			has_last = true;
			path_lengths_.push_back(path_total_);
			path_keys_.push_back(SampleKey{ i, u });
		}
	}
	return path_total_;
}

Array CinematicCameraNative::path_step_distance(double p_t, double p_speed, double p_ramp, bool p_loop) const {
	Array out;
	if (!std::isfinite(p_t) || !std::isfinite(p_speed) || !std::isfinite(p_ramp) || path_total_ <= 0.0) {
		out.append(true);
		out.append(0.0);
		return out;
	}
	if (p_loop) {
		double s = std::fmod(smooth_ramp_distance(p_t, p_speed, p_ramp), path_total_);
		if (s < 0.0) {
			s += path_total_;
		}
		out.append(false);
		out.append(s);
		return out;
	}
	const Vector2 m = smooth_ramped_move(p_t, path_total_, p_speed, p_ramp);
	out.append(p_t >= (double)m.y);
	out.append((double)m.x);
	return out;
}

Dictionary CinematicCameraNative::path_sample_s(double p_s) const {
	Dictionary out;
	if (path_points_.size() < 2 || path_lengths_.size() < 2 || !std::isfinite(p_s)) {
		return out;
	}
	int lo = 0;
	int hi = (int)path_lengths_.size() - 1;
	while (hi - lo > 1) {
		const int mid = (lo + hi) / 2;
		if (path_lengths_[(size_t)mid] <= p_s) {
			lo = mid;
		} else {
			hi = mid;
		}
	}
	const double span = path_lengths_[(size_t)hi] - path_lengths_[(size_t)lo];
	const double f = span > 0.0001 ? (p_s - path_lengths_[(size_t)lo]) / span : 0.0;
	const SampleKey &a = path_keys_[(size_t)lo];
	const SampleKey &b = path_keys_[(size_t)hi];
	const double u_b = (b.seg == a.seg) ? b.u : 1.0;
	const double u = a.u + (u_b - a.u) * f;
	PathPoint ctrl[4];
	get_ctrl(a.seg, ctrl);
	out["pos"] = cr_position(ctrl, u);
	out["yaw"] = cr_scalar(ctrl[0].yaw, ctrl[1].yaw, ctrl[2].yaw, ctrl[3].yaw, u);
	out["pitch"] = cr_scalar(ctrl[0].pitch, ctrl[1].pitch, ctrl[2].pitch, ctrl[3].pitch, u);
	out["fov"] = std::clamp(cr_scalar(ctrl[0].fov, ctrl[1].fov, ctrl[2].fov, ctrl[3].fov, u), 5.0, 120.0);
	return out;
}

// --- Tracking math & group clustering ---

int CinematicCameraNative::track_nearest_idx(const PackedVector3Array &p_points, const Vector3 &p_at,
		double p_reach) const {
	if (!p_at.is_finite() || !std::isfinite(p_reach)) {
		return -1;
	}
	int best_i = -1;
	double best_d = p_reach;
	const int n = p_points.size();
	const Vector3 *ptr = p_points.ptr();
	for (int i = 0; i < n; i++) {
		if (!ptr[i].is_finite()) {
			continue;
		}
		const double d = (double)ptr[i].distance_to(p_at);
		if (d < best_d) {
			best_d = d;
			best_i = i;
		}
	}
	return best_i;
}

Dictionary CinematicCameraNative::track_group_center(const PackedVector3Array &p_movers, const Vector3 &p_target,
		double p_reach, const Vector3 &p_target_vel, double p_heading) const {
	Dictionary out;
	if (!p_target.is_finite() || !std::isfinite(p_reach)) {
		return out;
	}
	Vector3 sum;
	int count = 0;
	const int n = p_movers.size();
	const Vector3 *ptr = p_movers.ptr();
	for (int i = 0; i < n; i++) {
		const Vector3 &p = ptr[i];
		if (!p.is_finite()) {
			continue;
		}
		const double dx = (double)p.x - (double)p_target.x;
		const double dz = (double)p.z - (double)p_target.z;
		if (std::sqrt(dx * dx + dz * dz) <= p_reach) {
			sum += p;
			count += 1;
		}
	}
	if (count == 0) {
		return out;
	}
	const Vector3 mid = sum / (real_t)count;
	const Basis hb(Vector3(0.0f, 1.0f, 0.0f), std::isfinite(p_heading) ? (real_t)p_heading : 0.0f);
	Vector3 f = (p_target_vel.is_finite() && p_target_vel.length() > 0.3f)
			? p_target_vel
			: hb.xform(Vector3(0.0f, 0.0f, -1.0f));
	f.y = 0.0f;
	if (f.length_squared() > 1e-8f) {
		f.normalize();
	} else {
		f = Vector3(0.0f, 0.0f, -1.0f);
	}
	out["pos"] = mid + Vector3(0.0f, 0.8f, 0.0f);
	out["forward"] = f;
	out["length"] = std::min(12.0, 2.0 + (double)count * 0.3);
	return out;
}

Array CinematicCameraNative::track_candidates_biters(const PackedInt64Array &p_units,
		const PackedVector3Array &p_positions, double p_group_reach) const {
	Array out;
	const int n = std::min((int)p_units.size(), (int)p_positions.size());
	if (n <= 0 || !std::isfinite(p_group_reach)) {
		return out;
	}
	const int64_t *u_ptr = p_units.ptr();
	const Vector3 *p_ptr = p_positions.ptr();
	std::vector<Vector3> centers;
	centers.reserve((size_t)std::min(n, 64));
	const double reach2 = p_group_reach * p_group_reach;
	for (int i = 0; i < n; i++) {
		const Vector3 &p = p_ptr[i];
		if (!p.is_finite()) {
			continue;
		}
		bool joined = false;
		for (const Vector3 &c : centers) {
			if ((double)c.distance_squared_to(p) <= reach2) {
				joined = true;
				break;
			}
		}
		if (!joined) {
			centers.push_back(p);
			Dictionary d;
			d["key"] = u_ptr[i];
			d["unit"] = u_ptr[i];
			d["train"] = (int64_t)0;
			d["pos"] = p;
			out.append(d);
		}
	}
	return out;
}

Dictionary CinematicCameraNative::track_solve_goal(const Vector3 &p_pos, const Vector3 &p_forward, const Vector3 &p_nose,
		double p_length, const String &p_placement, const Vector3 &p_fixed_spot, const String &p_kind,
		const Vector3 &p_target, const Vector3 &p_target_vel, double p_heading, double p_delta) const {
	Dictionary out;
	const Vector3 safe_pos = p_pos.is_finite() ? p_pos : Vector3();
	const Vector3 safe_target = p_target.is_finite() ? p_target : safe_pos;
	const Vector3 safe_vel = p_target_vel.is_finite() ? p_target_vel : Vector3();
	const double len = std::isfinite(p_length) ? p_length : 0.0;
	const double delta = (std::isfinite(p_delta) && p_delta > 0.0) ? p_delta : 0.0;

	Vector3 next_vel = safe_vel;
	if (delta > 0.0) {
		const Vector3 inst = (safe_pos - safe_target) / (real_t)delta;
		next_vel = safe_vel.lerp(inst, (real_t)smooth_blend(3.0, delta));
	}
	const double flat_speed = std::sqrt((double)next_vel.x * (double)next_vel.x + (double)next_vel.z * (double)next_vel.z);
	Vector3 fwd = p_forward.is_finite() ? p_forward : Vector3(0.0f, 0.0f, -1.0f);
	if (flat_speed > 0.6) {
		fwd = Vector3(next_vel.x, 0.0f, next_vel.z).normalized();
	}
	const double head_rate = (p_placement != "ride") ? 2.0 : 5.0;
	const double next_heading = lerp_angle_d(std::isfinite(p_heading) ? p_heading : 0.0,
			yaw_of_dir(fwd), smooth_blend(head_rate, delta));

	const Basis hb(Vector3(0.0f, 1.0f, 0.0f), (real_t)next_heading);
	const Vector3 f = hb.xform(Vector3(0.0f, 0.0f, -1.0f));
	const Vector3 right = hb.xform(Vector3(1.0f, 0.0f, 0.0f));

	Vector3 goal = safe_pos;
	Vector3 look = safe_pos + Vector3(0.0f, 1.0f, 0.0f);
	double stiffness = 2.6;
	if (p_placement == "behind") {
		goal = safe_pos - f * (real_t)(12.0 + len) + Vector3(0.0f, (real_t)(6.0 + len * 0.15), 0.0f);
		look = safe_pos + f * 6.0f + Vector3(0.0f, 1.0f, 0.0f);
	} else if (p_placement == "beside") {
		goal = safe_pos + right * (real_t)(14.0 + len * 0.4) + Vector3(0.0f, 4.0f, 0.0f) - f * (real_t)(len * 0.3);
		look = safe_pos - f * (real_t)(len * 0.3) + Vector3(0.0f, 1.0f, 0.0f);
	} else if (p_placement == "above") {
		goal = safe_pos + Vector3(0.0f, (real_t)(36.0 + len), 0.0f) - f * 8.0f;
		look = safe_pos + f * 4.0f;
	} else if (p_placement == "fixed") {
		goal = p_fixed_spot.is_finite() ? p_fixed_spot : safe_pos;
		look = safe_pos + Vector3(0.0f, 1.0f, 0.0f);
		stiffness = 1.5;
	} else if (p_placement == "ride") {
		const Vector3 nose = p_nose.is_finite() ? p_nose : safe_pos;
		goal = nose + f * 0.8f + Vector3(0.0f, 2.6f, 0.0f);
		look = goal + f * 30.0f - Vector3(0.0f, 3.0f, 0.0f);
		stiffness = 14.0;
	}
	if (p_kind == "rocket") {
		look = safe_pos;
	}

	out["target"] = safe_pos;
	out["target_vel"] = next_vel;
	out["heading"] = next_heading;
	out["goal"] = goal;
	out["look"] = look;
	out["stiffness"] = stiffness;
	return out;
}

void CinematicCameraNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("avi_header_bytes", "width", "height", "fps"), &CinematicCameraNative::avi_header_bytes);
	ClassDB::bind_method(D_METHOD("avi_frame_chunk", "jpeg"), &CinematicCameraNative::avi_frame_chunk);
	ClassDB::bind_method(D_METHOD("avi_idx1_bytes", "index_pairs"), &CinematicCameraNative::avi_idx1_bytes);

	ClassDB::bind_method(D_METHOD("smooth_blend", "rate", "delta"), &CinematicCameraNative::smooth_blend);
	ClassDB::bind_method(D_METHOD("smooth_ease_in_out", "t"), &CinematicCameraNative::smooth_ease_in_out);
	ClassDB::bind_method(D_METHOD("smooth_ramp_distance", "t", "speed", "ramp"), &CinematicCameraNative::smooth_ramp_distance);
	ClassDB::bind_method(D_METHOD("smooth_ramped_move", "t", "length", "speed", "ramp"), &CinematicCameraNative::smooth_ramped_move);
	ClassDB::bind_method(D_METHOD("spring_step", "value", "velocity", "started", "goal", "omega", "delta"), &CinematicCameraNative::spring_step);
	ClassDB::bind_method(D_METHOD("pose_look_at", "pos", "at"), &CinematicCameraNative::pose_look_at);

	ClassDB::bind_method(D_METHOD("path_clear"), &CinematicCameraNative::path_clear);
	ClassDB::bind_method(D_METHOD("path_build", "pos", "yaw", "pitch", "fov", "loop", "samples"),
			&CinematicCameraNative::path_build, DEFVAL(48));
	ClassDB::bind_method(D_METHOD("path_total"), &CinematicCameraNative::path_total);
	ClassDB::bind_method(D_METHOD("path_step_distance", "t", "speed", "ramp", "loop"),
			&CinematicCameraNative::path_step_distance);
	ClassDB::bind_method(D_METHOD("path_sample_s", "s"), &CinematicCameraNative::path_sample_s);

	ClassDB::bind_method(D_METHOD("track_nearest_idx", "points", "at", "reach"), &CinematicCameraNative::track_nearest_idx);
	ClassDB::bind_method(D_METHOD("track_group_center", "movers", "target", "reach", "target_vel", "heading"),
			&CinematicCameraNative::track_group_center);
	ClassDB::bind_method(D_METHOD("track_candidates_biters", "units", "positions", "group_reach"),
			&CinematicCameraNative::track_candidates_biters);
	ClassDB::bind_method(D_METHOD("track_solve_goal", "pos", "forward", "nose", "length", "placement",
			"fixed_spot", "kind", "target", "target_vel", "heading", "delta"),
			&CinematicCameraNative::track_solve_goal);
}

} // namespace godot
