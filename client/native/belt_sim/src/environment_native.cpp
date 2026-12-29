// SPDX-License-Identifier: GPL-3.0-or-later
#include "environment_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

using namespace godot;

namespace {

constexpr double ENV_MIN_DENOM = 1e-4;
constexpr double PI_VAL = 3.14159265358979323846;
constexpr double TAU_VAL = 6.28318530717958647692;
constexpr double BARE_LOG = 2.70805020110221; // std::log(15.0)
constexpr double SMOG_FROM_VAL = 40.0;
constexpr double SMOG_FULL_VAL = 4000.0;
constexpr double SMOG_LOG = 4.605170185988092; // std::log(4000.0 / 40.0) = std::log(100.0)

inline int64_t pack_chunk_key(int32_t p_x, int32_t p_y) {
	return (static_cast<int64_t>(p_x) << 32) | static_cast<uint32_t>(p_y);
}

inline Vector2i unpack_chunk_key(int64_t p_k) {
	return Vector2i(static_cast<int32_t>(p_k >> 32), static_cast<int32_t>(static_cast<uint32_t>(p_k & 0xffffffffLL)));
}

inline double clampd(double p_v, double p_lo, double p_hi) {
	return p_v < p_lo ? p_lo : (p_v > p_hi ? p_hi : p_v);
}

inline float clampf_val(float p_v, float p_lo, float p_hi) {
	return p_v < p_lo ? p_lo : (p_v > p_hi ? p_hi : p_v);
}

inline double lerpd(double p_a, double p_b, double p_t) {
	return p_a + (p_b - p_a) * p_t;
}

inline double move_toward_d(double p_from, double p_to, double p_delta) {
	if (std::abs(p_to - p_from) <= p_delta) {
		return p_to;
	}
	return p_from + (p_to > p_from ? p_delta : -p_delta);
}

inline int floor_div(int a, int b) {
	if (b <= 0) {
		return 0;
	}
	int d = a / b;
	int r = a % b;
	if (r != 0 && ((r < 0) != (b < 0))) {
		--d;
	}
	return d;
}

inline Vector2 compute_pol_levels(double p_p, double p_damage) {
	const double dmg = std::max(1.0, p_damage);
	const double dying = (p_p > dmg) ? clampd(std::log(p_p / dmg) / BARE_LOG, 0.0, 1.0) : 0.0;
	double smog = 0.0;
	if (p_p > SMOG_FROM_VAL) {
		smog = clampd(std::log(p_p / SMOG_FROM_VAL) / SMOG_LOG, 0.0, 1.0);
	}
	return Vector2((float)dying, (float)smog);
}

inline void append_quad(std::vector<Vector3> &p_verts, std::vector<Vector3> &p_norms,
		const Vector3 &p_00, const Vector3 &p_10, const Vector3 &p_11, const Vector3 &p_01,
		const Vector3 &p_n0, const Vector3 &p_n1, const Vector3 &p_desired) {
	if ((p_11 - p_00).cross(p_10 - p_00).dot(p_desired) >= 0.0f) {
		p_norms.push_back(p_n0); p_verts.push_back(p_00);
		p_norms.push_back(p_n1); p_verts.push_back(p_10);
		p_norms.push_back(p_n1); p_verts.push_back(p_11);
		p_norms.push_back(p_n0); p_verts.push_back(p_00);
		p_norms.push_back(p_n1); p_verts.push_back(p_11);
		p_norms.push_back(p_n0); p_verts.push_back(p_01);
	} else {
		p_norms.push_back(p_n0); p_verts.push_back(p_00);
		p_norms.push_back(p_n1); p_verts.push_back(p_11);
		p_norms.push_back(p_n1); p_verts.push_back(p_10);
		p_norms.push_back(p_n0); p_verts.push_back(p_00);
		p_norms.push_back(p_n0); p_verts.push_back(p_01);
		p_norms.push_back(p_n1); p_verts.push_back(p_11);
	}
}

inline void append_ring_band(std::vector<Vector3> &p_verts, std::vector<Vector3> &p_norms,
		int p_segs, float p_r0, float p_y0, float p_r1, float p_y1,
		float p_radial_sign, const Vector3 &p_desired_y) {
	const bool flat = std::abs(p_y1 - p_y0) < 0.001f;
	for (int k = 0; k < p_segs; k++) {
		const double a0 = (double)k / (double)p_segs * TAU_VAL;
		const double a1 = (double)(k + 1) / (double)p_segs * TAU_VAL;
		const float c0 = (float)std::cos(a0);
		const float s0 = (float)std::sin(a0);
		const float c1 = (float)std::cos(a1);
		const float s1 = (float)std::sin(a1);
		const Vector3 p00(p_r0 * c0, p_y0, p_r0 * s0);
		const Vector3 p10(p_r0 * c1, p_y0, p_r0 * s1);
		const Vector3 p11(p_r1 * c1, p_y1, p_r1 * s1);
		const Vector3 p01(p_r1 * c0, p_y1, p_r1 * s0);
		const Vector3 n0 = flat ? p_desired_y : Vector3(c0, 0.0f, s0) * p_radial_sign;
		const Vector3 n1 = flat ? p_desired_y : Vector3(c1, 0.0f, s1) * p_radial_sign;
		const Vector3 des = flat ? p_desired_y : ((n0 + n1) * 0.5f);
		append_quad(p_verts, p_norms, p00, p10, p11, p01, n0, n1, des);
	}
}

inline void append_box_seg(std::vector<Vector3> &p_verts, std::vector<Vector3> &p_norms,
		const Vector3 &p_lo, const Vector3 &p_hi) {
	const Vector3 up(0, 1, 0), down(0, -1, 0), right(1, 0, 0), left(-1, 0, 0), back(0, 0, 1), fwd(0, 0, -1);
	append_quad(p_verts, p_norms, Vector3(p_lo.x, p_hi.y, p_hi.z), Vector3(p_hi.x, p_hi.y, p_hi.z), Vector3(p_hi.x, p_hi.y, p_lo.z), Vector3(p_lo.x, p_hi.y, p_lo.z), up, up, up);
	append_quad(p_verts, p_norms, Vector3(p_lo.x, p_lo.y, p_lo.z), Vector3(p_hi.x, p_lo.y, p_lo.z), Vector3(p_hi.x, p_lo.y, p_hi.z), Vector3(p_lo.x, p_lo.y, p_hi.z), down, down, down);
	append_quad(p_verts, p_norms, Vector3(p_hi.x, p_hi.y, p_hi.z), Vector3(p_hi.x, p_hi.y, p_lo.z), Vector3(p_hi.x, p_lo.y, p_lo.z), Vector3(p_hi.x, p_lo.y, p_hi.z), right, right, right);
	append_quad(p_verts, p_norms, Vector3(p_lo.x, p_hi.y, p_lo.z), Vector3(p_lo.x, p_hi.y, p_hi.z), Vector3(p_lo.x, p_lo.y, p_hi.z), Vector3(p_lo.x, p_lo.y, p_lo.z), left, left, left);
	append_quad(p_verts, p_norms, Vector3(p_lo.x, p_hi.y, p_hi.z), Vector3(p_hi.x, p_hi.y, p_hi.z), Vector3(p_hi.x, p_lo.y, p_hi.z), Vector3(p_lo.x, p_lo.y, p_hi.z), back, back, back);
	append_quad(p_verts, p_norms, Vector3(p_hi.x, p_hi.y, p_lo.z), Vector3(p_lo.x, p_hi.y, p_lo.z), Vector3(p_lo.x, p_lo.y, p_lo.z), Vector3(p_hi.x, p_lo.y, p_lo.z), fwd, fwd, fwd);
}

inline void append_annulus_ring(std::vector<Vector3> &p_verts, std::vector<Vector3> &p_norms,
		int p_segs, float p_rin, float p_rout, float p_y0, float p_y1) {
	append_ring_band(p_verts, p_norms, p_segs, p_rin, p_y1, p_rout, p_y1, 1.0f, Vector3(0, 1, 0));
	append_ring_band(p_verts, p_norms, p_segs, p_rin, p_y0, p_rout, p_y0, 1.0f, Vector3(0, -1, 0));
	append_ring_band(p_verts, p_norms, p_segs, p_rout, p_y1, p_rout, p_y0, 1.0f, Vector3(0, 1, 0));
	append_ring_band(p_verts, p_norms, p_segs, p_rin, p_y1, p_rin, p_y0, -1.0f, Vector3(0, 1, 0));
}

inline bool radar_contains(const int32_t *p_r, int p_rcount, int32_t p_cx, int32_t p_cy) {
	for (int i = 0; i < p_rcount; i++) {
		const int32_t rx = p_r[i * 4];
		const int32_t ry = p_r[i * 4 + 1];
		const int32_t rw = p_r[i * 4 + 2];
		const int32_t rh = p_r[i * 4 + 3];
		if (p_cx >= rx && p_cx < rx + rw && p_cy >= ry && p_cy < ry + rh) {
			return true;
		}
	}
	return false;
}

inline bool char_sees_chunk(int32_t p_cx, int32_t p_cy, const Vector2 &p_char_pos, double p_char_rad) {
	if (p_char_rad < 0.0) {
		return false;
	}
	const double cx = (double)p_cx * 32.0 + 16.0;
	const double cy = (double)p_cy * 32.0 + 16.0;
	const double dx = cx - (double)p_char_pos.x;
	const double dy = cy - (double)p_char_pos.y;
	const double lim = p_char_rad + 16.0;
	return (dx * dx + dy * dy) <= (lim * lim);
}

inline void write_u32_le(uint8_t *p, uint32_t v) {
	p[0] = (uint8_t)(v & 0xffU);
	p[1] = (uint8_t)((v >> 8) & 0xffU);
	p[2] = (uint8_t)((v >> 16) & 0xffU);
	p[3] = (uint8_t)((v >> 24) & 0xffU);
}

inline void write_s32_le(uint8_t *p, int32_t v) {
	write_u32_le(p, static_cast<uint32_t>(v));
}

inline void write_f32_le(uint8_t *p, float v) {
	uint32_t u = 0;
	std::memcpy(&u, &v, sizeof(uint32_t));
	write_u32_le(p, u);
}

inline uint32_t read_u32_le(const uint8_t *p) {
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

inline int32_t read_s32_le(const uint8_t *p) {
	return static_cast<int32_t>(read_u32_le(p));
}

inline float read_f32_le(const uint8_t *p) {
	const uint32_t u = read_u32_le(p);
	float v = 0.0f;
	std::memcpy(&v, &u, sizeof(float));
	return v;
}

} // namespace

EnvironmentNative::EnvironmentNative() {
	_init_keys();
}

void EnvironmentNative::_init_keys() {
	sn_amount_ = StringName("amount");
	sn_capacity_ = StringName("capacity");
	sn_fluid_ = StringName("fluid");
	sn_cy_ = StringName("cy");
	sn_r_ = StringName("r");
	sn_half_len_ = StringName("half_len");
	sn_rgba_ = StringName("rgba");
	sn_far_cur_ = StringName("far_cur");
	sn_far_changed_ = StringName("far_changed");
	sn_smog_changed_ = StringName("smog_changed");
	sn_smog_chunks_ = StringName("smog_chunks");
	sn_smog_bounds_ = StringName("smog_bounds");
	sn_raw_ = StringName("raw");
	sn_dying_ = StringName("dying");
	sn_smog_ = StringName("smog");
	sn_aloft_ = StringName("aloft");
	sn_drawn_ = StringName("drawn");
	sn_hide_flags_ = StringName("hide_flags");
}

// --- FluidsPower ---------------------------------------------------------------------------------

Array EnvironmentNative::fp_build_pipe_fluid_mesh() const {
	constexpr int SEGS = 24;
	const int64_t vert_n = (SEGS + 1) * 2 + (1 + SEGS) * 2;
	const int64_t idx_n = SEGS * 6 + SEGS * 3 + SEGS * 3;
	PackedVector3Array verts;
	PackedVector3Array norms;
	PackedInt32Array idx;
	verts.resize(vert_n);
	norms.resize(vert_n);
	idx.resize(idx_n);

	Vector3 *vw = verts.ptrw();
	Vector3 *nw = norms.ptrw();
	int32_t *iw = idx.ptrw();

	int vi = 0;
	for (int i = 0; i <= SEGS; i++) {
		const double a = (double)i * TAU_VAL / (double)SEGS;
		const float c = (float)std::cos(a);
		const float s = (float)std::sin(a);
		vw[vi] = Vector3(c, s, -0.5f);
		nw[vi] = Vector3(c, s, 0.0f);
		vi++;
		vw[vi] = Vector3(c, s, 0.5f);
		nw[vi] = Vector3(c, s, 0.0f);
		vi++;
	}
	int ii = 0;
	for (int i = 0; i < SEGS; i++) {
		const int b = i * 2;
		iw[ii++] = b;
		iw[ii++] = b + 1;
		iw[ii++] = b + 3;
		iw[ii++] = b;
		iw[ii++] = b + 3;
		iw[ii++] = b + 2;
	}
	const int f_center = vi;
	vw[vi] = Vector3(0.0f, 0.0f, 0.5f);
	nw[vi] = Vector3(0.0f, 0.0f, 1.0f);
	vi++;
	for (int i = 0; i < SEGS; i++) {
		const double a = (double)i * TAU_VAL / (double)SEGS;
		vw[vi] = Vector3((float)std::cos(a), (float)std::sin(a), 0.5f);
		nw[vi] = Vector3(0.0f, 0.0f, 1.0f);
		vi++;
	}
	for (int i = 0; i < SEGS; i++) {
		const int curr = f_center + 1 + i;
		const int nxt = f_center + 1 + ((i + 1) % SEGS);
		iw[ii++] = f_center;
		iw[ii++] = nxt;
		iw[ii++] = curr;
	}
	const int b_center = vi;
	vw[vi] = Vector3(0.0f, 0.0f, -0.5f);
	nw[vi] = Vector3(0.0f, 0.0f, -1.0f);
	vi++;
	for (int i = 0; i < SEGS; i++) {
		const double a = (double)i * TAU_VAL / (double)SEGS;
		vw[vi] = Vector3((float)std::cos(a), (float)std::sin(a), -0.5f);
		nw[vi] = Vector3(0.0f, 0.0f, -1.0f);
		vi++;
	}
	for (int i = 0; i < SEGS; i++) {
		const int curr = b_center + 1 + i;
		const int nxt = b_center + 1 + ((i + 1) % SEGS);
		iw[ii++] = b_center;
		iw[ii++] = curr;
		iw[ii++] = nxt;
	}

	Array out;
	out.append(verts);
	out.append(norms);
	out.append(idx);
	return out;
}

Dictionary EnvironmentNative::fp_compute_pipe_cavity(const Array &p_glass_verts, bool p_horizontal,
		const AABB &p_aabb) const {
	bool any_glass = false;
	float axis_min = std::numeric_limits<float>::infinity();
	float axis_max = -std::numeric_limits<float>::infinity();
	float cross_min = std::numeric_limits<float>::infinity();
	float cross_max = -std::numeric_limits<float>::infinity();
	float y_min = std::numeric_limits<float>::infinity();
	float y_max = -std::numeric_limits<float>::infinity();

	for (int s = 0; s < p_glass_verts.size(); s++) {
		const Variant v = p_glass_verts[s];
		if (v.get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		const PackedVector3Array arr = v;
		const int64_t vn = arr.size();
		const Vector3 *vp = arr.ptr();
		for (int64_t i = 0; i < vn; i++) {
			any_glass = true;
			const Vector3 &pt = vp[i];
			const float along = p_horizontal ? pt.x : pt.z;
			const float across = p_horizontal ? pt.z : pt.x;
			axis_min = std::min(axis_min, along);
			axis_max = std::max(axis_max, along);
			cross_min = std::min(cross_min, across);
			cross_max = std::max(cross_max, across);
			y_min = std::min(y_min, pt.y);
			y_max = std::max(y_max, pt.y);
		}
	}

	Dictionary out;
	double half_len = 0.36;
	if (any_glass) {
		const double win_half = std::max((double)std::abs(axis_min), (double)std::abs(axis_max));
		half_len = clampd(win_half + 0.07, 0.25, 0.42);
		const double w = 0.5 * (double)(cross_max - cross_min);
		const double h = (double)(y_max - y_min);
		if (h > 0.02 && w > 0.05) {
			const double r = clampd((w * w + h * h) / (2.0 * h), 0.12, 0.46);
			const double cy = clampd((double)y_max - r, r, 1.2);
			out[sn_cy_] = cy;
			out[sn_r_] = std::max(r - 0.018, 0.08);
			out[sn_half_len_] = half_len;
			return out;
		}
	}
	const double cross_size = p_horizontal ? (double)p_aabb.size.z : (double)p_aabb.size.x;
	const double r_box = clampd(std::min(cross_size, (double)p_aabb.size.y) * 0.36, 0.10, 0.42);
	out[sn_cy_] = std::max((double)p_aabb.get_center().y, r_box);
	out[sn_r_] = r_box;
	out[sn_half_len_] = half_len;
	return out;
}

PackedFloat32Array EnvironmentNative::fp_pack_no_power_icons(const PackedVector2Array &p_pos,
		const PackedFloat32Array &p_tops, double p_icon_size) const {
	const int64_t n = std::min(p_pos.size(), p_tops.size());
	PackedFloat32Array out;
	out.resize(n * 12);
	if (n <= 0) {
		return out;
	}
	const Vector2 *pp = p_pos.ptr();
	const float *tp = p_tops.ptr();
	float *w = out.ptrw();
	const float sz = (float)p_icon_size;
	const float y_off = 0.25f + sz * 0.5f;
	for (int64_t i = 0; i < n; i++) {
		float *o = w + i * 12;
		o[0] = sz;   o[1] = 0.0f; o[2] = 0.0f; o[3] = pp[i].x;
		o[4] = 0.0f; o[5] = sz;   o[6] = 0.0f; o[7] = tp[i] + y_off;
		o[8] = 0.0f; o[9] = 0.0f; o[10] = sz;  o[11] = pp[i].y;
	}
	return out;
}

// The frame and glass of a storage tank's window for shaders/tank_window.gdshader, which bends it round the
// tank: [vertices, normals, uvs, uv2s, indices]. Vertex xy: shares of the glass's half size, z: tiles out of
// the wall; uv: tiles further out along the wall (the frame's width); uv2.x: 0 glass, 1 the frame's front,
// 2 its sides.
Array EnvironmentNative::fp_build_tank_window_mesh(double p_frame, double p_proud, double p_behind) const {
	constexpr int SEGS = 6; // across the glass, so it follows the wall
	constexpr float GLASS_OUT = 0.012f;
	const float f = (float)p_frame;
	const float out_z = (float)p_proud;
	const float back_z = -(float)p_behind;
	struct Edge {
		float share;
		float more;
	};
	Edge xs[SEGS + 3];
	xs[0] = { -1.0f, -f };
	for (int i = 0; i <= SEGS; i++) {
		xs[i + 1] = { -1.0f + 2.0f * (float)i / (float)SEGS, 0.0f };
	}
	xs[SEGS + 2] = { 1.0f, f };
	const Edge ys[4] = { { -1.0f, -f }, { -1.0f, 0.0f }, { 1.0f, 0.0f }, { 1.0f, f } };

	PackedVector3Array verts;
	PackedVector3Array norms;
	PackedVector2Array uvs;
	PackedVector2Array uv2s;
	PackedInt32Array idx;
	// Four corners round a face, in either order: turned clockwise seen from `n`, Godot's front.
	auto quad = [&](const Edge *ex, const Edge *ey, const float *ez, const Vector3 &n, float part) {
		const int32_t base = (int32_t)verts.size();
		Vector3 at[4];
		for (int k = 0; k < 4; k++) {
			at[k] = Vector3(ex[k].share + ex[k].more, ey[k].share + ey[k].more, ez[k]);
			verts.push_back(Vector3(ex[k].share, ey[k].share, ez[k]));
			norms.push_back(n);
			uvs.push_back(Vector2(ex[k].more, ey[k].more));
			uv2s.push_back(Vector2(part, 0.0f));
		}
		const bool counter = (at[1] - at[0]).cross(at[2] - at[0]).dot(n) > 0.0f;
		const int32_t order[6] = { 0, counter ? 2 : 1, counter ? 1 : 2, 0, counter ? 3 : 2, counter ? 2 : 3 };
		for (int32_t o : order) {
			idx.push_back(base + o);
		}
	};
	auto facing = [&](int x, int y, float z, float part) {
		const Edge ex[4] = { xs[x], xs[x + 1], xs[x + 1], xs[x] };
		const Edge ey[4] = { ys[y], ys[y], ys[y + 1], ys[y + 1] };
		const float ez[4] = { z, z, z, z };
		quad(ex, ey, ez, Vector3(0, 0, 1), part);
	};
	auto level_side = [&](int x, int y, float z0, float z1, float ny) { // along x, facing up or down
		const Edge ex[4] = { xs[x], xs[x + 1], xs[x + 1], xs[x] };
		const Edge ey[4] = { ys[y], ys[y], ys[y], ys[y] };
		const float ez[4] = { z0, z0, z1, z1 };
		quad(ex, ey, ez, Vector3(0, ny, 0), 2.0f);
	};
	auto upright_side = [&](int x, int y, float z0, float z1, float nx) { // along y, facing left or right
		const Edge ex[4] = { xs[x], xs[x], xs[x], xs[x] };
		const Edge ey[4] = { ys[y], ys[y + 1], ys[y + 1], ys[y] };
		const float ez[4] = { z0, z0, z1, z1 };
		quad(ex, ey, ez, Vector3(nx, 0, 0), 2.0f);
	};
	constexpr int CELLS = SEGS + 2;
	for (int x = 0; x < CELLS; x++) {
		const bool side = x == 0 || x == CELLS - 1;
		for (int y = 0; y < 3; y++) {
			const bool glass = !side && y == 1;
			facing(x, y, glass ? GLASS_OUT : out_z, glass ? 0.0f : 1.0f);
		}
		level_side(x, 0, back_z, out_z, -1.0f);
		level_side(x, 3, back_z, out_z, 1.0f);
		if (!side) {
			level_side(x, 1, GLASS_OUT, out_z, 1.0f);
			level_side(x, 2, GLASS_OUT, out_z, -1.0f);
		}
	}
	for (int y = 0; y < 3; y++) {
		upright_side(0, y, back_z, out_z, -1.0f);
		upright_side(CELLS, y, back_z, out_z, 1.0f);
	}
	upright_side(1, 1, GLASS_OUT, out_z, 1.0f);
	upright_side(CELLS - 1, 1, GLASS_OUT, out_z, -1.0f);

	Array out;
	out.append(verts);
	out.append(norms);
	out.append(uvs);
	out.append(uv2s);
	out.append(idx);
	return out;
}

// Where a window goes on a tank's model nobody measured by hand: the wall seen from the south (+z), turned by
// `p_turn`. [the wall's distance south of the middle, its radius, the window's middle height, half its glass's
// width and height], in Factorio's proportions of the wall (its picture's glass: 0.56 of the wall's height, half
// as wide as high, just over the wall's middle); empty without an upright wall of half a tile.
PackedFloat32Array EnvironmentNative::fp_measure_tank_wall(const Array &p_surfaces, const Basis &p_turn) const {
	constexpr int ROWS = 48;
	constexpr double ROW = 0.05;
	constexpr int COLS = 3;
	constexpr double SIDE = 0.2;
	constexpr double SAME_WALL = 0.04;
	constexpr double FLAT_RADIUS = 50.0;
	constexpr int64_t VERTEX = 0; // Mesh::ARRAY_VERTEX, ARRAY_INDEX
	constexpr int64_t INDEX = 12;
	constexpr double NOTHING = -1e9;
	const double cols[COLS] = { -SIDE, 0.0, SIDE };
	double reach[COLS][ROWS];
	for (auto &col : reach) {
		std::fill(col, col + ROWS, NOTHING);
	}
	for (int64_t s = 0; s < p_surfaces.size(); s++) {
		if (p_surfaces[s].get_type() != Variant::ARRAY) {
			continue;
		}
		const Array arrays = p_surfaces[s];
		if (arrays.size() <= INDEX || arrays[VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		const PackedVector3Array verts = arrays[VERTEX];
		const Variant kept_idx = arrays[INDEX];
		const PackedInt32Array idx = kept_idx.get_type() == Variant::PACKED_INT32_ARRAY
				? kept_idx.operator PackedInt32Array()
				: PackedInt32Array();
		const int64_t vn = verts.size();
		std::vector<Vector3> pts((size_t)vn);
		for (int64_t i = 0; i < vn; i++) {
			pts[(size_t)i] = p_turn.xform(verts[i]);
		}
		const bool indexed = !idx.is_empty();
		const int32_t *ip = idx.ptr();
		const int64_t n = indexed ? idx.size() : vn;
		for (int64_t i = 0; i + 2 < n; i += 3) {
			const int64_t ia = indexed ? ip[i] : i;
			const int64_t ib = indexed ? ip[i + 1] : i + 1;
			const int64_t ic = indexed ? ip[i + 2] : i + 2;
			if (std::min(ia, std::min(ib, ic)) < 0 || std::max(ia, std::max(ib, ic)) >= vn) {
				continue;
			}
			const Vector3 &a = pts[(size_t)ia];
			const Vector3 &b = pts[(size_t)ib];
			const Vector3 &c = pts[(size_t)ic];
			const double det = ((double)b.x - a.x) * ((double)c.y - a.y) - ((double)c.x - a.x) * ((double)b.y - a.y);
			if (std::abs(det) < 1e-12 || std::max(a.z, std::max(b.z, c.z)) <= 0.0f) {
				continue;
			}
			const double x0 = std::min(a.x, std::min(b.x, c.x));
			const double x1 = std::max(a.x, std::max(b.x, c.x));
			const double y0 = std::min(a.y, std::min(b.y, c.y));
			const double y1 = std::max(a.y, std::max(b.y, c.y));
			const int r0 = (int)clampd(std::ceil(y0 / ROW - 0.5), 0.0, (double)ROWS);
			const int r1 = (int)clampd(std::floor(y1 / ROW - 0.5), -1.0, (double)(ROWS - 1));
			for (int k = 0; k < COLS; k++) {
				if (cols[k] < x0 || cols[k] > x1) {
					continue;
				}
				for (int r = r0; r <= r1; r++) {
					const double px = cols[k] - a.x;
					const double py = ((double)r + 0.5) * ROW - a.y;
					const double u = (px * ((double)c.y - a.y) - ((double)c.x - a.x) * py) / det;
					const double v = (((double)b.x - a.x) * py - px * ((double)b.y - a.y)) / det;
					if (u < -1e-6 || v < -1e-6 || u + v > 1.0 + 1e-6) {
						continue;
					}
					const double z = a.z + u * ((double)b.z - a.z) + v * ((double)c.z - a.z);
					reach[k][r] = std::max(reach[k][r], z);
				}
			}
		}
	}
	int first = 0;
	int count = 0;
	for (int i = 0; i < ROWS; i++) {
		double lo = reach[1][i];
		double hi = lo;
		int j = i;
		for (; j < ROWS; j++) {
			if (reach[0][j] <= 0.0 || reach[1][j] <= 0.0 || reach[2][j] <= 0.0) {
				break;
			}
			lo = std::min(lo, reach[1][j]);
			hi = std::max(hi, reach[1][j]);
			if (hi - lo > SAME_WALL) {
				break;
			}
		}
		if (j - i > count) {
			first = i;
			count = j - i;
		}
	}
	PackedFloat32Array out;
	const double wall = count * ROW;
	if (wall < 0.5 - 1e-6) {
		return out;
	}
	double face = 0.0;
	double bend = 0.0;
	for (int i = first; i < first + count; i++) {
		face = std::max(face, reach[1][i]);
		bend += reach[1][i] - 0.5 * (reach[0][i] + reach[2][i]);
	}
	bend /= count;
	const double half_h = clampd(wall * 0.28, 0.15, 0.4);
	out.resize(5);
	float *w = out.ptrw();
	w[0] = (float)face;
	w[1] = (float)(bend < 0.002 ? FLAT_RADIUS : clampd((SIDE * SIDE + bend * bend) / (2.0 * bend), 0.4, FLAT_RADIUS));
	w[2] = (float)(first * ROW + wall * 0.51);
	w[3] = (float)(half_h * 0.5);
	w[4] = (float)half_h;
	return out;
}

// The tank windows' MultiMesh buffer (transform, colour, custom data: 20 floats each) and whether a level is
// still on its way: [buffer, moving]. A shape is 6 floats: fp_measure_tank_wall's five and the frame's shade.
// A fill below 0 is unknown (nothing read there now): the last one stays, -1 before the first. `p_cols` linear, alpha 1 for a gas.
// The transform's scale carries the glass's half size and the wall's radius, its origin is on the wall's axis.
// `p_clock` is the shader's f3d_anim_time (below 0: none, levels jump). Tanks not listed are forgotten.
Array EnvironmentNative::fp_pack_tank_windows(const PackedInt64Array &p_units, const PackedVector2Array &p_pos,
		const PackedFloat32Array &p_shapes, const PackedFloat32Array &p_fills, const PackedColorArray &p_cols,
		const Vector2 &p_clock, double p_glide) {
	constexpr int SHAPE = 6;
	constexpr int STRIDE = 20;
	int64_t n = std::min(p_units.size(), p_pos.size());
	n = std::min(n, p_shapes.size() / SHAPE);
	n = std::min(n, std::min(p_fills.size(), p_cols.size()));
	const bool clocked = p_clock.x >= 0.0f && p_glide > 0.0;
	const bool odd = p_clock.y < p_clock.x;
	const float now = odd ? p_clock.y : p_clock.x;
	std::unordered_map<int64_t, TankLevel> levels;
	levels.reserve((size_t)n);
	PackedFloat32Array buffer;
	buffer.resize(n * STRIDE);
	float *w = buffer.ptrw();
	bool moving = false;
	for (int64_t i = 0; i < n; i++) {
		const float fill = p_fills[i];
		TankLevel level;
		const auto was = tank_levels_.find(p_units[i]);
		if (was == tank_levels_.end() || !was->second.known) {
			level.from = level.to = fill >= 0.0f ? fill : -1.0f;
			level.col = p_cols[i];
			level.known = fill >= 0.0f;
		} else {
			level = was->second;
			const float age = (level.odd ? p_clock.y : p_clock.x) - level.start;
			const float share = !clocked || age < 0.0f ? 1.0f : clampf_val(age / (float)p_glide, 0.0f, 1.0f);
			if (share >= 1.0f) {
				level.from = level.to;
			}
			if (fill >= 0.0f && std::abs(fill - level.to) > 1e-5f) {
				level.from += (level.to - level.from) * share;
				level.to = fill;
				level.start = now;
				level.odd = odd;
				if (!clocked) {
					level.from = fill;
				}
			}
			if (fill > 0.0f) { // (an emptying tank keeps its fluid's colour)
				level.col = p_cols[i];
			}
		}
		moving = moving || level.from != level.to;
		levels[p_units[i]] = level;

		const float *shape = p_shapes.ptr() + i * SHAPE;
		const Vector2 pos = p_pos[i];
		float *o = w + i * STRIDE;
		std::fill(o, o + STRIDE, 0.0f);
		o[0] = shape[3];
		o[3] = pos.x;
		o[5] = shape[4];
		o[7] = shape[2];
		o[10] = shape[1];
		o[11] = pos.y + shape[0] - shape[1];
		o[12] = level.col.r;
		o[13] = level.col.g;
		o[14] = level.col.b;
		o[15] = shape[5];
		o[16] = level.from;
		o[17] = level.to;
		o[18] = level.start;
		o[19] = (level.odd ? 1.0f : 0.0f) + (level.col.a > 0.5f ? 2.0f : 0.0f);
	}
	tank_levels_.swap(levels);
	Array out;
	out.append(buffer);
	out.append(moving);
	return out;
}

bool EnvironmentNative::fp_fl_windows_changed(const PackedInt32Array &p_units, const Dictionary &p_before,
		const Dictionary &p_after) const {
	const int64_t n = p_units.size();
	const int32_t *up = p_units.ptr();
	for (int64_t i = 0; i < n; i++) {
		const int64_t u = up[i];
		const bool has_a = p_before.has(u);
		const bool has_b = p_after.has(u);
		if (!has_a && !has_b) {
			continue;
		}
		if (!has_a || !has_b) {
			return true;
		}
		const Array arr_a = p_before[u];
		const Array arr_b = p_after[u];
		if (arr_a.is_empty() || arr_b.is_empty()) {
			if (arr_a.is_empty() != arr_b.is_empty()) {
				return true;
			}
			continue;
		}
		const Dictionary ba = arr_a[0];
		const Dictionary bb = arr_b[0];
		if ((int64_t)ba[sn_amount_] != (int64_t)bb[sn_amount_] ||
				(int64_t)ba[sn_capacity_] != (int64_t)bb[sn_capacity_] ||
				(String)ba[sn_fluid_] != (String)bb[sn_fluid_]) {
			return true;
		}
	}
	return false;
}

// --- Pollution -----------------------------------------------------------------------------------

Vector2 EnvironmentNative::pol_levels(double p_p, double p_damage) const {
	return compute_pol_levels(p_p, p_damage);
}

void EnvironmentNative::pol_clear() {
	pol_map_.clear();
	pol_smog_chunks_.resize(0);
	pol_smog_bounds_ = Rect2i();
}

int EnvironmentNative::pol_target_count() const {
	int cnt = 0;
	for (const auto &kv : pol_map_) {
		if (kv.second.has_target) {
			cnt++;
		}
	}
	return cnt;
}

int EnvironmentNative::pol_shown_count() const {
	int cnt = 0;
	for (const auto &kv : pol_map_) {
		if (kv.second.has_shown) {
			cnt++;
		}
	}
	return cnt;
}

bool EnvironmentNative::pol_has_target(const Vector2i &p_c) const {
	const auto it = pol_map_.find(pack_chunk_key(p_c.x, p_c.y));
	return it != pol_map_.end() && it->second.has_target;
}

int EnvironmentNative::pol_set_chunk(const Vector2i &p_c, double p_amount, double p_damage, bool p_check_live,
		const Rect2i &p_live_rect) {
	if (p_check_live && p_live_rect.has_point(p_c)) {
		return 0;
	}
	const int64_t key = pack_chunk_key(p_c.x, p_c.y);
	const Vector2 level = compute_pol_levels(p_amount, p_damage);
	int flags = 0; // bit 0 = redraw, bit 1 = easing, bit 2 = dirty_disk
	auto it = pol_map_.find(key);
	if (p_amount > 0.0 && level != Vector2()) {
		if (it == pol_map_.end()) {
			PolEntry e;
			e.raw = (float)p_amount;
			e.tx = level.x;
			e.ty = level.y;
			e.sx = level.x;
			e.sy = level.y;
			e.has_target = true;
			e.has_shown = true;
			pol_map_.emplace(key, e);
			flags |= 1 | 4;
		} else {
			PolEntry &e = it->second;
			const bool was_shown = e.has_shown;
			const bool changed = !e.has_target || e.tx != level.x || e.ty != level.y;
			e.raw = (float)p_amount;
			e.tx = level.x;
			e.ty = level.y;
			e.has_target = true;
			if (!was_shown) {
				e.sx = level.x;
				e.sy = level.y;
				e.has_shown = true;
				flags |= 1 | 4;
			} else if (changed) {
				flags |= 2 | 4;
			}
		}
	} else if (it != pol_map_.end()) {
		PolEntry &e = it->second;
		if (e.has_target || e.has_shown || e.raw > 0.0f) {
			e.raw = 0.0f;
			e.tx = 0.0f;
			e.ty = 0.0f;
			e.has_target = false;
			if (!e.has_shown) {
				pol_map_.erase(it);
			}
			flags |= 2 | 4;
		}
	}
	return flags;
}

int EnvironmentNative::pol_update_damage(double p_new_damage) {
	const double dmg = std::max(1.0, p_new_damage);
	int flags = 2 | 4; // easing + dirty_disk
	for (auto it = pol_map_.begin(); it != pol_map_.end();) {
		PolEntry &e = it->second;
		if (e.raw > 0.0f) {
			const Vector2 lvl = compute_pol_levels((double)e.raw, dmg);
			if (lvl != Vector2()) {
				e.tx = lvl.x;
				e.ty = lvl.y;
				e.has_target = true;
				if (!e.has_shown) {
					e.sx = lvl.x;
					e.sy = lvl.y;
					e.has_shown = true;
					flags |= 1;
				}
				++it;
				continue;
			}
		}
		e.raw = 0.0f;
		e.tx = 0.0f;
		e.ty = 0.0f;
		e.has_target = false;
		if (!e.has_shown) {
			it = pol_map_.erase(it);
		} else {
			++it;
		}
	}
	return flags;
}

int EnvironmentNative::pol_handle(int p_cx, int p_cy, int p_w, const Array &p_values, double p_damage,
		bool p_cache_enabled, const Rect2i &p_live_rect, const Vector2i &p_focus_chunk,
		int p_live_clear_radius) {
	int flags = 0;
	if (!p_cache_enabled) {
		for (auto it = pol_map_.begin(); it != pol_map_.end();) {
			PolEntry &e = it->second;
			e.raw = 0.0f;
			e.tx = 0.0f;
			e.ty = 0.0f;
			e.has_target = false;
			if (!e.has_shown) {
				it = pol_map_.erase(it);
			} else {
				++it;
			}
		}
		if (p_w > 0) {
			const double dmg = std::max(1.0, p_damage);
			const int cnt = std::min((int)p_values.size(), p_w * p_w);
			for (int i = 0; i < cnt; i++) {
				const double p = (double)p_values[i];
				if (p > 0.0) {
					const Vector2 lvl = compute_pol_levels(p, dmg);
					if (lvl != Vector2()) {
						const int64_t key = pack_chunk_key(p_cx + (i % p_w), p_cy + (i / p_w));
						PolEntry &e = pol_map_[key];
						e.raw = (float)p;
						e.tx = lvl.x;
						e.ty = lvl.y;
						e.has_target = true;
						if (!e.has_shown) {
							e.sx = lvl.x;
							e.sy = lvl.y;
							e.has_shown = true;
							flags |= 1;
						}
					}
				}
			}
		}
		flags |= 2;
		return flags;
	}

	if (p_w > 0) {
		const int cnt = std::min((int)p_values.size(), p_w * p_w);
		for (int i = 0; i < cnt; i++) {
			const double p = (double)p_values[i];
			flags |= pol_set_chunk(Vector2i(p_cx + (i % p_w), p_cy + (i / p_w)), p, p_damage, false, p_live_rect);
		}
	} else {
		const bool has_live = p_live_rect.size != Vector2i();
		const Rect2i focus_rect(
				p_focus_chunk - Vector2i(p_live_clear_radius, p_live_clear_radius),
				Vector2i(p_live_clear_radius * 2 + 1, p_live_clear_radius * 2 + 1));
		for (auto it = pol_map_.begin(); it != pol_map_.end();) {
			const Vector2i c = unpack_chunk_key(it->first);
			if (it->second.has_target && ((has_live && p_live_rect.has_point(c)) || focus_rect.has_point(c))) {
				it->second.has_target = false;
				it->second.raw = 0.0f;
				it->second.tx = 0.0f;
				it->second.ty = 0.0f;
				flags |= 4;
				if (!it->second.has_shown) {
					it = pol_map_.erase(it);
					continue;
				}
			}
			++it;
		}
	}
	flags |= 2;
	return flags;
}

int EnvironmentNative::pol_handle_sparse(const Array &p_values, double p_damage, const Rect2i &p_live_rect) {
	int flags = 0;
	const int n = (int)p_values.size();
	for (int i = 0; i + 2 < n; i += 3) {
		const Vector2i c((int32_t)p_values[i], (int32_t)p_values[i + 1]);
		if (p_live_rect.has_point(c)) {
			continue;
		}
		const double p = (double)p_values[i + 2];
		flags |= pol_set_chunk(c, p, p_damage, false, p_live_rect);
	}
	return flags;
}

void EnvironmentNative::pol_trim_cache(const Vector2i &p_focus_chunk, int p_max_chunks) {
	if (p_max_chunks <= 0) {
		return;
	}
	std::vector<std::pair<int64_t, int64_t>> targets;
	targets.reserve(pol_map_.size());
	for (const auto &kv : pol_map_) {
		if (kv.second.has_target) {
			const Vector2i c = unpack_chunk_key(kv.first);
			const int64_t dx = (int64_t)c.x - p_focus_chunk.x;
			const int64_t dy = (int64_t)c.y - p_focus_chunk.y;
			targets.push_back({dx * dx + dy * dy, kv.first});
		}
	}
	if ((int)targets.size() <= p_max_chunks) {
		return;
	}
	const size_t drop = targets.size() - (size_t)p_max_chunks;
	std::nth_element(targets.begin(), targets.begin() + (ptrdiff_t)drop, targets.end(),
			[](const std::pair<int64_t, int64_t> &a, const std::pair<int64_t, int64_t> &b) {
				return a.first > b.first;
			});
	for (size_t i = 0; i < drop; i++) {
		auto it = pol_map_.find(targets[i].second);
		if (it != pol_map_.end()) {
			it->second.has_target = false;
			it->second.raw = 0.0f;
			it->second.tx = 0.0f;
			it->second.ty = 0.0f;
			if (!it->second.has_shown) {
				pol_map_.erase(it);
			}
		}
	}
}

bool EnvironmentNative::pol_ease(double p_delta, double p_ease_sec) {
	const double step = p_delta / std::max(p_ease_sec, ENV_MIN_DENOM);
	bool moving = false;
	for (auto it = pol_map_.begin(); it != pol_map_.end();) {
		PolEntry &e = it->second;
		if (!e.has_shown && e.has_target) {
			e.sx = 0.0f;
			e.sy = 0.0f;
			e.has_shown = true;
		}
		if (!e.has_shown) {
			++it;
			continue;
		}
		const float want_x = e.has_target ? e.tx : 0.0f;
		const float want_y = e.has_target ? e.ty : 0.0f;
		if (e.sx == want_x && e.sy == want_y) {
			if (!e.has_target) {
				it = pol_map_.erase(it);
				continue;
			}
			++it;
			continue;
		}
		e.sx = (float)move_toward_d((double)e.sx, (double)want_x, step);
		e.sy = (float)move_toward_d((double)e.sy, (double)want_y, step);
		moving = true;
		++it;
	}
	return moving;
}

Dictionary EnvironmentNative::pol_write_grid(const Vector2i &p_origin, const Vector2i &p_far_origin, int p_size,
		int p_far_size, int p_far_cell, int p_aloft_radius, double p_smog_shown,
		bool p_want_smog, const PackedByteArray &p_far_prev) {
	const int sz = std::max(1, p_size);
	const int fsz = std::max(1, p_far_size);
	const int fcell = std::max(1, p_far_cell);
	const int arad = std::clamp(p_aloft_radius, 0, 2);

	PackedByteArray rgba;
	rgba.resize((int64_t)sz * sz * 4);
	uint8_t *rp = rgba.ptrw();
	for (int64_t i = 0; i < (int64_t)sz * sz; i++) {
		rp[i * 4 + 0] = 0;
		rp[i * 4 + 1] = 0;
		rp[i * 4 + 2] = 0;
		rp[i * 4 + 3] = 255;
	}

	PackedByteArray far_cur;
	far_cur.resize((int64_t)fsz * fsz);
	uint8_t *fp = far_cur.ptrw();
	std::fill(fp, fp + (int64_t)fsz * fsz, 0);

	if (p_want_smog) {
		pol_local_grid_.assign((size_t)sz * (size_t)sz, 0.0f);
		pol_blur_tmp_.assign((size_t)sz * (size_t)sz, 0.0f);
	}

	bool has_smog = false;
	int min_x = sz, min_y = sz, max_x = -1, max_y = -1;

	for (const auto &kv : pol_map_) {
		if (!kv.second.has_shown) {
			continue;
		}
		const Vector2i c = unpack_chunk_key(kv.first);
		const float vx = kv.second.sx;
		const float vy = kv.second.sy;

		const int fx = floor_div(c.x - p_far_origin.x, fcell);
		const int fy = floor_div(c.y - p_far_origin.y, fcell);
		if (fx >= 0 && fx < fsz && fy >= 0 && fy < fsz) {
			const int b = (int)std::lround(clampd((double)vx, 0.0, 1.0) * 255.0);
			const int fidx = fy * fsz + fx;
			if (b > (int)fp[fidx]) {
				fp[fidx] = (uint8_t)std::clamp(b, 0, 255);
			}
		}

		const int lx = c.x - p_origin.x;
		const int ly = c.y - p_origin.y;
		if (lx >= 0 && lx < sz && ly >= 0 && ly < sz) {
			const int64_t idx = (int64_t)ly * sz + lx;
			rp[idx * 4 + 0] = (uint8_t)std::clamp((int)std::lround(clampd((double)vx, 0.0, 1.0) * 255.0), 0, 255);
			rp[idx * 4 + 1] = (uint8_t)std::clamp((int)std::lround(clampd((double)vy, 0.0, 1.0) * 255.0), 0, 255);
			if (p_want_smog) {
				pol_local_grid_[(size_t)idx] = vy;
				if ((double)vy >= p_smog_shown) {
					has_smog = true;
					min_x = std::min(min_x, lx);
					min_y = std::min(min_y, ly);
					max_x = std::max(max_x, lx);
					max_y = std::max(max_y, ly);
				}
			}
		}
	}

	std::vector<Vector2i> smoggy;
	Rect2i smog_bounds;
	if (has_smog) {
		const int bx0 = std::max(0, min_x - arad);
		const int by0 = std::max(0, min_y - arad);
		const int bx1 = std::min(sz - 1, max_x + arad);
		const int by1 = std::min(sz - 1, max_y + arad);
		constexpr float W[5] = {0.12f, 0.22f, 0.32f, 0.22f, 0.12f};

		for (int y = by0; y <= by1; y++) {
			const int row_off = y * sz;
			for (int x = bx0; x <= bx1; x++) {
				float hsum = 0.0f;
				for (int k = -arad; k <= arad; k++) {
					const int sx = x + k;
					if (sx >= 0 && sx < sz) {
						hsum += W[k + 2] * pol_local_grid_[(size_t)(row_off + sx)];
					}
				}
				pol_blur_tmp_[(size_t)(row_off + x)] = hsum;
			}
		}

		for (int y = by0; y <= by1; y++) {
			const int row_off = y * sz;
			for (int x = bx0; x <= bx1; x++) {
				float vsum = 0.0f;
				for (int k = -arad; k <= arad; k++) {
					const int sy = y + k;
					if (sy >= by0 && sy <= by1) {
						vsum += W[k + 2] * pol_blur_tmp_[(size_t)(sy * sz + x)];
					}
				}
				const float local_g = pol_local_grid_[(size_t)(row_off + x)];
				const float aloft = clampf_val(std::max(local_g * 0.72f, vsum * 1.18f), 0.0f, 1.0f);
				if ((double)local_g >= p_smog_shown || (double)aloft >= p_smog_shown) {
					const int64_t idx = (int64_t)row_off + x;
					rp[idx * 4 + 2] = (uint8_t)std::clamp((int)std::lround((double)aloft * 255.0), 0, 255);
					rp[idx * 4 + 3] = 255;
					const Vector2i c(p_origin.x + x, p_origin.y + y);
					smog_bounds = smoggy.empty() ? Rect2i(c, Vector2i(1, 1)) : smog_bounds.merge(Rect2i(c, Vector2i(1, 1)));
					smoggy.push_back(c);
				}
			}
		}
	}

	bool smog_changed = ((int64_t)smoggy.size() * 2 != pol_smog_chunks_.size());
	if (!smog_changed && !smoggy.empty()) {
		const int32_t *prev_s = pol_smog_chunks_.ptr();
		for (size_t i = 0; i < smoggy.size(); i++) {
			if (prev_s[i * 2] != smoggy[i].x || prev_s[i * 2 + 1] != smoggy[i].y) {
				smog_changed = true;
				break;
			}
		}
	}
	if (smog_changed) {
		pol_smog_chunks_.resize((int64_t)smoggy.size() * 2);
		int32_t *sw = pol_smog_chunks_.ptrw();
		for (size_t i = 0; i < smoggy.size(); i++) {
			sw[i * 2] = smoggy[i].x;
			sw[i * 2 + 1] = smoggy[i].y;
		}
		pol_smog_bounds_ = smog_bounds;
	}

	bool far_changed = (p_far_prev.size() != far_cur.size());
	if (!far_changed && !far_cur.is_empty()) {
		far_changed = std::memcmp(p_far_prev.ptr(), far_cur.ptr(), (size_t)far_cur.size()) != 0;
	}

	Dictionary out;
	out[sn_rgba_] = rgba;
	out[sn_far_cur_] = far_cur;
	out[sn_far_changed_] = far_changed;
	out[sn_smog_changed_] = smog_changed;
	out[sn_smog_chunks_] = pol_smog_chunks_;
	out[sn_smog_bounds_] = pol_smog_bounds_;
	return out;
}

bool EnvironmentNative::pol_smog_in_view(const Rect2i &p_rect) const {
	if (pol_smog_chunks_.is_empty()) {
		return false;
	}
	if (!p_rect.intersects(pol_smog_bounds_)) {
		return false;
	}
	const int64_t n = pol_smog_chunks_.size() / 2;
	const int32_t *sp = pol_smog_chunks_.ptr();
	for (int64_t i = 0; i < n; i++) {
		if (p_rect.has_point(Vector2i(sp[i * 2], sp[i * 2 + 1]))) {
			return true;
		}
	}
	return false;
}

Variant EnvironmentNative::pol_view_chunks(const PackedVector3Array &p_origins, const PackedVector3Array &p_rays,
		double p_low, int p_pad) const {
	const int64_t n = std::min(p_origins.size(), p_rays.size());
	if (n <= 0) {
		return Variant();
	}
	const Vector3 *org = p_origins.ptr();
	const Vector3 *ray = p_rays.ptr();
	double lo_x = std::numeric_limits<double>::infinity();
	double lo_y = std::numeric_limits<double>::infinity();
	double hi_x = -std::numeric_limits<double>::infinity();
	double hi_y = -std::numeric_limits<double>::infinity();

	if (!std::isfinite(p_low)) {
		return Variant();
	}
	for (int64_t i = 0; i < n; i++) {
		if (!org[i].is_finite() || !ray[i].is_finite() || (double)org[i].y <= p_low || (double)ray[i].y > -0.01) {
			return Variant();
		}
		const double t = (p_low - (double)org[i].y) / (double)ray[i].y;
		const double hx = (double)org[i].x + (double)ray[i].x * t;
		const double hz = (double)org[i].z + (double)ray[i].z * t;
		if (!std::isfinite(hx) || !std::isfinite(hz)) {
			return Variant();
		}
		lo_x = std::min(lo_x, std::min((double)org[i].x, hx));
		lo_y = std::min(lo_y, std::min((double)org[i].z, hz));
		hi_x = std::max(hi_x, std::max((double)org[i].x, hx));
		hi_y = std::max(hi_y, std::max((double)org[i].z, hz));
	}
	lo_x = std::clamp(lo_x, -1e9, 1e9);
	lo_y = std::clamp(lo_y, -1e9, 1e9);
	hi_x = std::clamp(hi_x, -1e9, 1e9);
	hi_y = std::clamp(hi_y, -1e9, 1e9);
	const int pad = std::clamp(p_pad, 0, 1024);
	const Vector2i a((int)std::floor(lo_x / 32.0) - pad, (int)std::floor(lo_y / 32.0) - pad);
	const Vector2i b((int)std::floor(hi_x / 32.0) + pad, (int)std::floor(hi_y / 32.0) + pad);
	return Rect2i(a, b - a + Vector2i(1, 1));
}

Dictionary EnvironmentNative::pol_sample_at(const Vector2 &p_point) const {
	Dictionary out;
	if (pol_map_.empty() || !p_point.is_finite()) {
		out[sn_raw_] = 0.0;
		out[sn_dying_] = 0.0;
		out[sn_smog_] = 0.0;
		out[sn_aloft_] = 0.0;
		return out;
	}
	const double gx = std::clamp((double)p_point.x / 32.0 - 0.5, -1e9, 1e9);
	const double gy = std::clamp((double)p_point.y / 32.0 - 0.5, -1e9, 1e9);
	const int ix = (int)std::floor(gx);
	const int iy = (int)std::floor(gy);
	const double fx = gx - (double)ix;
	const double fy = gy - (double)iy;

	auto get_shown = [&](int x, int y) -> Vector2 {
		const auto it = pol_map_.find(pack_chunk_key(x, y));
		if (it != pol_map_.end() && it->second.has_shown) {
			return Vector2(it->second.sx, it->second.sy);
		}
		return Vector2();
	};
	auto get_raw = [&](int x, int y) -> double {
		const auto it = pol_map_.find(pack_chunk_key(x, y));
		return (it != pol_map_.end()) ? (double)it->second.raw : 0.0;
	};

	const Vector2 v00 = get_shown(ix, iy);
	const Vector2 v10 = get_shown(ix + 1, iy);
	const Vector2 v01 = get_shown(ix, iy + 1);
	const Vector2 v11 = get_shown(ix + 1, iy + 1);

	const Vector2 va = v00.lerp(v10, (float)fx);
	const Vector2 vb = v01.lerp(v11, (float)fx);
	const Vector2 dying_smog = va.lerp(vb, (float)fy);

	const double r00 = get_raw(ix, iy);
	const double r10 = get_raw(ix + 1, iy);
	const double r01 = get_raw(ix, iy + 1);
	const double r11 = get_raw(ix + 1, iy + 1);
	const double raw_val = lerpd(lerpd(r00, r10, fx), lerpd(r01, r11, fx), fy);

	const int cx = (int)std::llround(gx);
	const int cy = (int)std::llround(gy);
	double wsum = 0.0;
	for (int dy = -1; dy <= 1; dy++) {
		for (int dx = -1; dx <= 1; dx++) {
			const double w = (dx == 0 && dy == 0) ? 0.24 : ((dx == 0 || dy == 0) ? 0.12 : 0.07);
			wsum += (double)get_shown(cx + dx, cy + dy).y * w;
		}
	}
	const double smog = clampd((double)dying_smog.y, 0.0, 1.0);
	const double aloft = clampd(std::max(smog * 0.85, wsum * 1.12), 0.0, 1.0);

	out[sn_raw_] = raw_val;
	out[sn_dying_] = clampd((double)dying_smog.x, 0.0, 1.0);
	out[sn_smog_] = smog;
	out[sn_aloft_] = aloft;
	return out;
}

PackedByteArray EnvironmentNative::pol_serialize_raw(double p_damage) const {
	std::vector<std::pair<int64_t, float>> items;
	items.reserve(pol_map_.size());
	for (const auto &kv : pol_map_) {
		if (kv.second.raw > 0.0f) {
			items.push_back({kv.first, kv.second.raw});
		}
	}
	PackedByteArray buf;
	if (items.empty()) {
		return buf;
	}
	buf.resize(16 + (int64_t)items.size() * 12);
	uint8_t *w = buf.ptrw();
	w[0] = 'Z'; w[1] = 'P'; w[2] = 'O'; w[3] = 'L';
	write_u32_le(w + 4, 1U);
	write_f32_le(w + 8, (float)p_damage);
	write_u32_le(w + 12, (uint32_t)items.size());
	int64_t off = 16;
	for (const auto &it : items) {
		const Vector2i c = unpack_chunk_key(it.first);
		write_s32_le(w + off, c.x);
		write_s32_le(w + off + 4, c.y);
		write_f32_le(w + off + 8, it.second);
		off += 12;
	}
	return buf;
}

double EnvironmentNative::pol_deserialize_raw(const PackedByteArray &p_buf, double p_fallback_damage) {
	if (p_buf.size() < 16) {
		return -1.0;
	}
	const uint8_t *r = p_buf.ptr();
	if (r[0] != 'Z' || r[1] != 'P' || r[2] != 'O' || r[3] != 'L') {
		return -1.0;
	}
	if (read_u32_le(r + 4) != 1U) {
		return -1.0;
	}
	const double dmg = std::max(1.0, (double)read_f32_le(r + 8));
	const uint32_t cnt = read_u32_le(r + 12);
	if (cnt > 262144U || p_buf.size() < 16 + (int64_t)cnt * 12) {
		return -1.0;
	}
	for (uint32_t i = 0; i < cnt; i++) {
		const int64_t off = 16 + (int64_t)i * 12;
		const int32_t cx = read_s32_le(r + off);
		const int32_t cy = read_s32_le(r + off + 4);
		const float p = read_f32_le(r + off + 8);
		if (p > 0.0f) {
			const Vector2 lvl = compute_pol_levels((double)p, dmg);
			if (lvl != Vector2()) {
				PolEntry &e = pol_map_[pack_chunk_key(cx, cy)];
				e.raw = p;
				e.tx = lvl.x;
				e.ty = lvl.y;
				e.sx = lvl.x;
				e.sy = lvl.y;
				e.has_target = true;
				e.has_shown = true;
			}
		}
	}
	(void)p_fallback_damage;
	return dmg;
}

Dictionary EnvironmentNative::pol_export_raw() const {
	Dictionary d;
	for (const auto &kv : pol_map_) {
		if (kv.second.raw > 0.0f) {
			d[unpack_chunk_key(kv.first)] = (double)kv.second.raw;
		}
	}
	return d;
}

void EnvironmentNative::pol_import_raw(const Dictionary &p_raw, double p_damage) {
	const double dmg = std::max(1.0, p_damage);
	const Array keys = p_raw.keys();
	for (int i = 0; i < keys.size(); i++) {
		const Variant kv = keys[i];
		if (kv.get_type() != Variant::VECTOR2I) {
			continue;
		}
		const Vector2i c = kv;
		const double p = (double)p_raw[kv];
		if (p > 0.0) {
			const Vector2 lvl = compute_pol_levels(p, dmg);
			if (lvl != Vector2()) {
				PolEntry &e = pol_map_[pack_chunk_key(c.x, c.y)];
				e.raw = (float)p;
				e.tx = lvl.x;
				e.ty = lvl.y;
				e.sx = lvl.x;
				e.sy = lvl.y;
				e.has_target = true;
				e.has_shown = true;
			}
		}
	}
}

// --- Rockets -------------------------------------------------------------------------------------

double EnvironmentNative::rkt_ignition_at(double p_t, double p_ignite_after, double p_engine_start) const {
	return clampd((p_t - p_ignite_after) / std::max(p_engine_start, ENV_MIN_DENOM), 0.0, 1.0);
}

double EnvironmentNative::rkt_climb_at(double p_t, double p_climb_scale, double p_climb_power) const {
	return p_climb_scale * std::pow(std::max(p_t, 0.0), p_climb_power);
}

PackedFloat64Array EnvironmentNative::rkt_step_launch(double p_t, double p_delta, bool p_driven, double p_driven_h,
		double p_driven_ign, const PackedFloat64Array &p_params) const {
	PackedFloat64Array out;
	out.resize(10);
	if (p_params.size() < 8) {
		return out;
	}
	const double *P = p_params.ptr();
	const double rocket_sink = P[0];
	const double ignite_after = P[1];
	const double engine_start = std::max(P[2], ENV_MIN_DENOM);
	const double lift_after = P[3];
	const double climb_scale = P[4];
	const double climb_power = P[5];
	const double hatch_glow_h = P[6];
	const bool vfx_on = P[7] > 0.5;
	const double shake_scale = p_params.size() > 8 ? P[8] : 1.0;

	const double t = p_t + p_delta;
	const double ignition = p_driven ? p_driven_ign : clampd((t - ignite_after) / engine_start, 0.0, 1.0);
	const double climbed = p_driven ? p_driven_h : (climb_scale * std::pow(std::max(t - lift_after, 0.0), climb_power));
	const double y = -rocket_sink + climbed;
	const double shake_amp = (0.045 * ignition + 0.025 * ignition * ignition) * (1.0 - clampd(climbed / 45.0, 0.0, 1.0)) * shake_scale;
	const double sx = (std::sin(t * 53.0) * 0.7 + std::cos(t * 19.0) * 0.3) * shake_amp;
	const double sz = (std::cos(t * 47.0) * 0.7 + std::sin(t * 23.0) * 0.3) * shake_amp;
	const double flicker = 0.85 + 0.10 * std::sin(t * 37.0) + 0.05 * std::cos(t * 71.0);
	const double glow_y = std::max(y, hatch_glow_h);
	const double far = 1.0 - clampd((climbed - 120.0) / 140.0, 0.0, 1.0);
	const double energy = vfx_on ? ((climbed > 0.1 ? 14.0 : 8.0) * ignition * far * flicker) : (6.0 * ignition * flicker);
	const double shaft_heat = ignition * (1.0 - clampd(climbed / 48.0, 0.0, 1.0));

	double *w = out.ptrw();
	w[0] = ignition;
	w[1] = climbed;
	w[2] = y;
	w[3] = sx;
	w[4] = sz;
	w[5] = flicker;
	w[6] = glow_y;
	w[7] = far;
	w[8] = energy;
	w[9] = shaft_heat;
	return out;
}

PackedFloat64Array EnvironmentNative::rkt_step_silo(int p_phase, int p_prev_phase, double p_since, double p_keep,
		double p_glow, double p_ember, double p_shock, double p_lift, double p_clamps,
		double p_work_glow, double p_rise_p, bool p_launching, double p_delta,
		const PackedFloat64Array &p_params) const {
	PackedFloat64Array out;
	out.resize(15);
	if (p_params.size() < 7) {
		return out;
	}
	const double *P = p_params.ptr();
	const double door_time = P[0];
	const double rise_time = std::max(P[1], ENV_MIN_DENOM);
	const double blink_time = std::max(P[2], ENV_MIN_DENOM);
	const double elev_ret_time = std::max(P[3], ENV_MIN_DENOM);
	const double clamp_eng_time = std::max(P[4], ENV_MIN_DENOM);
	const double clamp_rel_time = std::max(P[5], ENV_MIN_DENOM);
	const int silo_opening = (int)P[6];
	const int silo_rising = silo_opening + 1;
	const int silo_up = silo_opening + 2;
	const int silo_closing = silo_opening + 3;

	double since = (p_phase != p_prev_phase) ? 0.0 : p_since;
	double rise_p = (p_phase == silo_rising && p_prev_phase < silo_rising) ? 0.0 : p_rise_p;
	since += p_delta;

	double keep = (p_phase >= silo_opening && p_phase != silo_closing) ? (door_time + 0.5) : p_keep;
	keep -= p_delta;
	const double dead_flag = (keep <= 0.0) ? 1.0 : 0.0;

	double glow = p_launching ? p_glow : move_toward_d(p_glow, 0.0, p_delta * 2.5);
	double lift = p_lift;
	double clamps = p_clamps;
	double work_goal = 0.0;

	if (p_phase == silo_opening) {
		lift = move_toward_d(lift, 0.0, p_delta / elev_ret_time);
		clamps = move_toward_d(clamps, 0.0, p_delta / clamp_rel_time);
		if (since > 0.6) {
			work_goal = 0.55;
		}
	} else if (p_phase == silo_rising) {
		rise_p = clampd(rise_p + p_delta / rise_time, 0.0, 1.0);
		lift = rise_p * rise_p * (3.0 - 2.0 * rise_p);
		clamps = move_toward_d(clamps, 0.0, p_delta / clamp_rel_time);
		work_goal = 1.0;
	} else if (p_phase == silo_up) {
		if (!p_launching) {
			lift = move_toward_d(lift, 1.0, p_delta / 1.5);
			if (lift >= 0.96) {
				clamps = move_toward_d(clamps, 1.0, p_delta / clamp_eng_time);
			} else {
				clamps = move_toward_d(clamps, 0.0, p_delta / clamp_rel_time);
			}
			if (clamps < 0.95) {
				work_goal = 0.45;
			}
		} else {
			clamps = move_toward_d(clamps, 0.0, p_delta / clamp_rel_time);
		}
	} else if (p_phase == silo_closing) {
		lift = move_toward_d(lift, 0.0, p_delta / elev_ret_time);
		clamps = move_toward_d(clamps, 0.0, p_delta / clamp_rel_time);
	} else {
		if (!p_launching) {
			lift = move_toward_d(lift, 0.0, p_delta / elev_ret_time);
		}
		clamps = move_toward_d(clamps, 0.0, p_delta / clamp_rel_time);
	}

	const double work_glow = move_toward_d(p_work_glow, work_goal, p_delta * 2.2);
	const double ember = move_toward_d(p_ember, 0.0, p_delta * 0.14);
	double shock = p_shock;
	if (shock > 0.0 && shock < 1.0) {
		shock = std::min(shock + p_delta / 0.65, 1.0);
		if (shock >= 1.0) {
			shock = 0.0;
		}
	}
	double blink = 0.0;
	if (p_phase == silo_opening || p_phase == silo_closing) {
		blink = 0.5 + 0.5 * std::sin(since * TAU_VAL / blink_time - PI_VAL * 0.5);
	} else if (glow > 0.05) {
		blink = 0.5 + 0.5 * std::sin(since * TAU_VAL / 0.45);
	}

	const Color c_a(1.0f, 0.55f, 0.18f, 1.0f);
	const Color c_b(1.0f, 0.14f, 0.08f, 1.0f);
	Color pit_col = c_a.lerp(c_b, (float)clampd((1.0 - glow) * blink, 0.0, 1.0));
	double pit_energy = std::max(glow * 12.0, std::max(ember * 2.5, blink * 1.4));
	if (pit_energy < work_glow * 2.4) {
		pit_energy = work_glow * 2.4;
		pit_col = Color(1.0f, 0.76f, 0.42f, 1.0f);
	}

	double *w = out.ptrw();
	w[0] = since;
	w[1] = keep;
	w[2] = glow;
	w[3] = lift;
	w[4] = clamps;
	w[5] = work_glow;
	w[6] = rise_p;
	w[7] = ember;
	w[8] = shock;
	w[9] = blink;
	w[10] = pit_energy;
	w[11] = pit_col.r;
	w[12] = pit_col.g;
	w[13] = pit_col.b;
	w[14] = dead_flag;
	return out;
}

PackedFloat32Array EnvironmentNative::rkt_pack_asteroid_chunks(const PackedVector2Array &p_pos,
		const PackedVector2Array &p_vel, const PackedVector2Array &p_off,
		const PackedFloat32Array &p_phase, const PackedByteArray &p_held,
		double p_dt, double p_t, double p_scale, double p_height, double p_settle, int p_mm_cap) const {
	int64_t n = p_pos.size();
	n = std::min(n, p_vel.size());
	n = std::min(n, p_off.size());
	n = std::min(n, p_phase.size());
	n = std::min(n, p_held.size());
	n = std::min<int64_t>(n, std::max(0, p_mm_cap));

	PackedFloat32Array out;
	const int64_t cap = std::max<int64_t>(0, p_mm_cap);
	out.resize(cap * 12);
	if (n <= 0) {
		return out;
	}

	const Vector2 *pp = p_pos.ptr();
	const Vector2 *vp = p_vel.ptr();
	const Vector2 *op = p_off.ptr();
	const float *php = p_phase.ptr();
	const uint8_t *hp = p_held.ptr();
	float *w = out.ptrw();

	const Vector3 axis = Vector3(0.3f, 1.0f, 0.2f).normalized();
	const Vector3 sc((float)p_scale, (float)p_scale, (float)p_scale);
	const float exp_f = (float)std::exp(-p_dt * p_settle);
	const float h = (float)p_height;
	const float fdt = (float)p_dt;

	for (int64_t i = 0; i < n; i++) {
		float *o = w + i * 12;
		if (hp[i] != 0) {
			o[0] = 0.0001f; o[1] = 0.0f; o[2] = 0.0f; o[3] = 0.0f;
			o[4] = 0.0f; o[5] = 0.0001f; o[6] = 0.0f; o[7] = 0.0f;
			o[8] = 0.0f; o[9] = 0.0f; o[10] = 0.0001f; o[11] = 0.0f;
			continue;
		}
		const Vector2 p = pp[i] + vp[i] * fdt + op[i] * exp_f;
		const Basis b = Basis(axis, (float)(p_t * 0.8 + (double)php[i])).scaled(sc);
		o[0] = b.rows[0][0]; o[1] = b.rows[0][1]; o[2] = b.rows[0][2]; o[3] = p.x;
		o[4] = b.rows[1][0]; o[5] = b.rows[1][1]; o[6] = b.rows[1][2]; o[7] = h;
		o[8] = b.rows[2][0]; o[9] = b.rows[2][1]; o[10] = b.rows[2][2]; o[11] = p.y;
	}
	return out;
}

// One frame of a layer of passing asteroids: [the rocks that went round this frame, then a MultiMesh
// buffer for each slot (a model; p_caps: its instance count)]. A rock's z runs on by the distance
// travelled, wrapped into a box p_params[LENGTH] long round the platform; its size goes to nothing over
// the last FADE tiles at both ends, so going round is never seen, and near the camera (NEAR0 to NEAR1).
Array EnvironmentNative::rkt_pack_passing(const PackedVector3Array &p_pos, const PackedFloat32Array &p_size,
		const PackedFloat32Array &p_phase, const PackedInt32Array &p_slot, const PackedInt32Array &p_caps,
		const PackedFloat64Array &p_params, const Vector3 &p_camera) const {
	enum { DIST, LAST_DIST, LENGTH, FADE, WEST, EAST, CENTRE_Z, NEAR0, NEAR1, SHOWN, SPIN, PARAMS };
	Array out;
	const int64_t n = std::min(std::min(p_pos.size(), p_size.size()), std::min(p_phase.size(), p_slot.size()));
	const int64_t slots = p_caps.size();
	if (p_params.size() < PARAMS || p_params[LENGTH] <= 0.0) {
		return out;
	}
	const double *q = p_params.ptr();
	const double length = q[LENGTH];
	std::vector<PackedFloat32Array> buffers((size_t)slots);
	std::vector<float *> at((size_t)slots, nullptr);
	std::vector<int32_t> used((size_t)slots, 0);
	for (int64_t s = 0; s < slots; s++) {
		buffers[(size_t)s].resize((int64_t)std::max(0, p_caps[s]) * 12);
		buffers[(size_t)s].fill(0.0f);
		at[(size_t)s] = buffers[(size_t)s].ptrw();
	}
	PackedInt32Array wrapped;
	const Vector3 *pp = p_pos.ptr();
	for (int64_t i = 0; i < n; i++) {
		const double run = pp[i].z + q[DIST];
		const double lap = std::floor(run / length);
		if (lap != std::floor((pp[i].z + q[LAST_DIST]) / length)) {
			wrapped.push_back((int32_t)i);
		}
		const int32_t s = p_slot[i];
		if (s < 0 || s >= slots || used[(size_t)s] >= p_caps[s]) {
			continue;
		}
		float *o = at[(size_t)s] + (int64_t)(used[(size_t)s]++) * 12;
		const double along = run - lap * length;
		const Vector3 p((float)((pp[i].x < 0.0f ? q[WEST] : q[EAST]) + pp[i].x), pp[i].y,
				(float)(q[CENTRE_Z] - length * 0.5 + along));
		double k = clampd(std::min(along, length - along) / std::max(q[FADE], 0.001), 0.0, 1.0);
		k = k * k * (3.0 - 2.0 * k) * q[SHOWN];
		if (q[NEAR1] > q[NEAR0]) {
			const double c = clampd((p.distance_to(p_camera) - q[NEAR0]) / (q[NEAR1] - q[NEAR0]), 0.0, 1.0);
			k *= c * c * (3.0 - 2.0 * c);
		}
		const float scale = (float)std::max(k * p_size[i], 0.0001);
		// Each rock turns about an axis of its own, some faster than others.
		const double a = p_phase[i];
		const Vector3 axis = Vector3((float)std::sin(a * 5.0), (float)std::cos(a * 3.0) + 1.3f, (float)std::sin(a * 7.0 + 1.0)).normalized();
		const double rate = 0.6 + 0.4 * std::sin(a * 11.0);
		const Basis b = Basis(axis, (float)std::fmod(q[SPIN] * rate + a, TAU_VAL)).scaled(Vector3(scale, scale, scale));
		o[0] = b.rows[0][0]; o[1] = b.rows[0][1]; o[2] = b.rows[0][2]; o[3] = p.x;
		o[4] = b.rows[1][0]; o[5] = b.rows[1][1]; o[6] = b.rows[1][2]; o[7] = p.y;
		o[8] = b.rows[2][0]; o[9] = b.rows[2][1]; o[10] = b.rows[2][2]; o[11] = p.z;
	}
	out.push_back(wrapped);
	for (int64_t s = 0; s < slots; s++) {
		out.push_back(buffers[(size_t)s]);
	}
	return out;
}

// The tiles of a chunk (p_size a side) that are a platform's deck: not empty space (p_kinds 2) nor
// unknown ids. An empty rect without any.
Rect2i EnvironmentNative::rkt_deck_rect(const PackedInt32Array &p_ids, const PackedByteArray &p_kinds, int p_size) const {
	if (p_size <= 0 || p_ids.size() != (int64_t)p_size * p_size) {
		return Rect2i();
	}
	const int32_t *ids = p_ids.ptr();
	const uint8_t *kinds = p_kinds.ptr();
	int x0 = p_size, y0 = p_size, x1 = -1, y1 = -1;
	for (int y = 0; y < p_size; y++) {
		for (int x = 0; x < p_size; x++) {
			const int32_t id = ids[y * p_size + x];
			if (id >= 0 && id < p_kinds.size() && kinds[id] != 2) {
				x0 = std::min(x0, x);
				x1 = std::max(x1, x);
				y0 = std::min(y0, y);
				y1 = std::max(y1, y);
			}
		}
	}
	return x1 < 0 ? Rect2i() : Rect2i(x0, y0, x1 - x0 + 1, y1 - y0 + 1);
}

// --- RocketVfx -----------------------------------------------------------------------------------

void EnvironmentNative::rvfx_reset() {
	rvfx_smoke_.clear();
	rvfx_smoke_cursor_ = 0;
	rvfx_sparks_.clear();
	rvfx_spark_cursor_ = 0;
}

void EnvironmentNative::rvfx_emit_smoke(const Vector3 &p_pos, const Vector3 &p_vel, double p_size0, double p_size1,
		double p_life, const Color &p_color, double p_heat, double p_drag, double p_rise,
		double p_spin_rate, double p_seed, double p_spin, double p_spin_vel, int p_capacity) {
	if (p_capacity <= 0) {
		return;
	}
	SmokePuff p;
	p.pos = p_pos;
	p.vel = p_vel;
	p.age = 0.0f;
	p.life = (float)std::max(p_life, 0.05);
	p.size0 = (float)p_size0;
	p.size1 = (float)p_size1;
	p.color = p_color;
	p.heat = (float)clampd(p_heat, 0.0, 1.0);
	p.seed = (float)p_seed;
	p.spin = (float)p_spin;
	p.spin_rate = (float)p_spin_vel;
	p.drag = (float)p_drag;
	p.rise = (float)p_rise;
	(void)p_spin_rate;

	if ((int)rvfx_smoke_.size() >= p_capacity) {
		const int idx = rvfx_smoke_cursor_ % (int)rvfx_smoke_.size();
		rvfx_smoke_[(size_t)idx] = p;
		rvfx_smoke_cursor_ = (idx + 1) % p_capacity;
	} else {
		rvfx_smoke_.push_back(p);
	}
}

void EnvironmentNative::rvfx_emit_spark(const Vector3 &p_pos, const Vector3 &p_vel, double p_life, const Color &p_color,
		double p_width, double p_drag, int p_capacity) {
	if (p_capacity <= 0) {
		return;
	}
	Spark sp;
	sp.pos = p_pos;
	sp.vel = p_vel;
	sp.age = 0.0f;
	sp.life = (float)std::max(p_life, 0.05);
	sp.color = p_color;
	sp.width = (float)p_width;
	sp.drag = (float)p_drag;

	if ((int)rvfx_sparks_.size() >= p_capacity) {
		const int idx = rvfx_spark_cursor_ % (int)rvfx_sparks_.size();
		rvfx_sparks_[(size_t)idx] = sp;
		rvfx_spark_cursor_ = (idx + 1) % p_capacity;
	} else {
		rvfx_sparks_.push_back(sp);
	}
}

int EnvironmentNative::rvfx_step_smoke(double p_delta, int p_capacity) {
	int n = (int)rvfx_smoke_.size();
	if (n == 0) {
		return 0;
	}
	const int cap = std::max(n, p_capacity);
	const int64_t need = (int64_t)cap * 20;
	if (rvfx_smoke_buf_.size() != need) {
		rvfx_smoke_buf_.resize(need);
	}
	float *buf = rvfx_smoke_buf_.ptrw();
	const bool move = p_delta > 0.0;
	const float fdt = (float)p_delta;
	int i = 0;
	int64_t o = 0;
	while (i < n) {
		SmokePuff &p = rvfx_smoke_[(size_t)i];
		p.age += fdt;
		if (p.age >= p.life) {
			n--;
			if (i < n) {
				rvfx_smoke_[(size_t)i] = rvfx_smoke_[(size_t)n];
			}
			rvfx_smoke_.pop_back();
			continue;
		}
		if (move) {
			if (p.rise != 0.0f) {
				p.vel.y += p.rise * fdt;
			}
			if (p.drag > 0.0f) {
				p.vel *= std::max(0.0f, 1.0f - p.drag * fdt);
			}
			p.pos += p.vel * fdt;
			if (p.pos.y < 0.05f) {
				p.pos.y = 0.05f;
				p.vel.y = std::max(p.vel.y, 0.25f);
			}
			p.spin += p.spin_rate * fdt;
		}
		const double t = (double)p.age / std::max((double)p.life, ENV_MIN_DENOM);
		const float sz = (float)lerpd((double)p.size0, (double)p.size1, std::sqrt(t));
		const double fade_in = clampd(t / 0.12, 0.0, 1.0);
		const double fade_out = clampd((1.0 - t) / 0.55, 0.0, 1.0);
		const float alpha = (float)((double)p.color.a * fade_in * fade_out);
		const float heat_now = (float)((double)p.heat * std::pow(std::max(1.0 - t * 1.45, 0.0), 1.6));

		buf[o + 0] = sz;   buf[o + 1] = 0.0f; buf[o + 2] = 0.0f;  buf[o + 3] = p.pos.x;
		buf[o + 4] = 0.0f; buf[o + 5] = sz;   buf[o + 6] = 0.0f;  buf[o + 7] = p.pos.y;
		buf[o + 8] = 0.0f; buf[o + 9] = 0.0f; buf[o + 10] = 1.0f; buf[o + 11] = p.pos.z;
		buf[o + 12] = p.color.r; buf[o + 13] = p.color.g; buf[o + 14] = p.color.b; buf[o + 15] = alpha;
		buf[o + 16] = p.seed; buf[o + 17] = heat_now; buf[o + 18] = p.spin; buf[o + 19] = (float)t;
		i++;
		o += 20;
	}
	return n;
}

int EnvironmentNative::rvfx_step_sparks(double p_delta, int p_capacity) {
	int n = (int)rvfx_sparks_.size();
	if (n == 0) {
		return 0;
	}
	const int cap = std::max(n, p_capacity);
	const int64_t need = (int64_t)cap * 20;
	if (rvfx_spark_buf_.size() != need) {
		rvfx_spark_buf_.resize(need);
	}
	float *buf = rvfx_spark_buf_.ptrw();
	const bool move = p_delta > 0.0;
	const float fdt = (float)p_delta;
	int i = 0;
	int64_t o = 0;
	while (i < n) {
		Spark &sp = rvfx_sparks_[(size_t)i];
		sp.age += fdt;
		if (sp.age >= sp.life) {
			n--;
			if (i < n) {
				rvfx_sparks_[(size_t)i] = rvfx_sparks_[(size_t)n];
			}
			rvfx_sparks_.pop_back();
			continue;
		}
		if (move) {
			sp.vel.y -= 18.0f * fdt;
			if (sp.drag > 0.0f) {
				sp.vel *= std::max(0.0f, 1.0f - sp.drag * fdt);
			}
			sp.pos += sp.vel * fdt;
			if (sp.pos.y < 0.12f && sp.vel.y < 0.0f) {
				sp.pos.y = 0.12f;
				sp.vel.y = -sp.vel.y * 0.35f;
				sp.vel.x *= 0.72f;
				sp.vel.z *= 0.72f;
			}
		}
		const double t = (double)sp.age / std::max((double)sp.life, ENV_MIN_DENOM);
		const float fade = (float)(1.0 - t * t);
		buf[o + 0] = 1.0f; buf[o + 1] = 0.0f; buf[o + 2] = 0.0f;  buf[o + 3] = sp.pos.x;
		buf[o + 4] = 0.0f; buf[o + 5] = 1.0f; buf[o + 6] = 0.0f;  buf[o + 7] = sp.pos.y;
		buf[o + 8] = 0.0f; buf[o + 9] = 0.0f; buf[o + 10] = 1.0f; buf[o + 11] = sp.pos.z;
		buf[o + 12] = sp.color.r; buf[o + 13] = sp.color.g; buf[o + 14] = sp.color.b; buf[o + 15] = sp.color.a * fade;
		buf[o + 16] = sp.vel.x; buf[o + 17] = sp.vel.y; buf[o + 18] = sp.vel.z;
		buf[o + 19] = sp.width * (float)lerpd(1.0, 0.4, t);
		i++;
		o += 20;
	}
	return n;
}

int EnvironmentNative::rvfx_pack_beacons(const PackedVector3Array &p_pos, const PackedColorArray &p_col,
		const PackedFloat32Array &p_gh, int p_capacity) {
	int64_t n = std::min(p_pos.size(), std::min(p_col.size(), p_gh.size()));
	n = std::min<int64_t>(n, std::max(0, p_capacity));
	if (n <= 0) {
		return 0;
	}
	const int64_t need = (int64_t)p_capacity * 16;
	if (rvfx_beacon_buf_.size() != need) {
		rvfx_beacon_buf_.resize(need);
	}
	const Vector3 *pp = p_pos.ptr();
	const Color *cp = p_col.ptr();
	const float *gp = p_gh.ptr();
	float *buf = rvfx_beacon_buf_.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const float s = 0.75f + 0.55f * cp[i].a;
		float *o = buf + i * 16;
		o[0] = s;    o[1] = 0.0f; o[2] = 0.0f; o[3] = pp[i].x;
		o[4] = 0.0f; o[5] = s;    o[6] = 0.0f; o[7] = pp[i].y + gp[i];
		o[8] = 0.0f; o[9] = 0.0f; o[10] = s;   o[11] = pp[i].z;
		o[12] = cp[i].r; o[13] = cp[i].g; o[14] = cp[i].b; o[15] = cp[i].a;
	}
	return (int)n;
}

PackedFloat64Array EnvironmentNative::rvfx_plume_params(double p_throttle, double p_climbed, double p_flicker) const {
	PackedFloat64Array out;
	out.resize(9);
	const bool active = p_throttle > 0.01;
	const double length = lerpd(6.5, 22.0, clampd(p_climbed / 18.0, 0.0, 1.0)) * lerpd(0.6, 1.0, p_throttle);
	const double eff = p_throttle * p_flicker;
	const double ts = lerpd(0.75, 1.35, clampd(eff, 0.0, 1.0));
	const double side_len = lerpd(1.6, 5.2, clampd(p_climbed / 18.0, 0.0, 1.0)) * lerpd(0.65, 1.0, p_throttle);
	const double s_eff = eff * 0.92;
	double *w = out.ptrw();
	w[0] = active ? 1.0 : 0.0;
	w[1] = eff;
	w[2] = length * 0.9;
	w[3] = length;
	w[4] = ts;
	w[5] = s_eff;
	w[6] = side_len * 0.9;
	w[7] = side_len;
	w[8] = eff * 1.15;
	return out;
}

PackedFloat64Array EnvironmentNative::rvfx_silo_kinematics(double p_lift, double p_clamps, double p_work_glow,
		double p_gh, double p_shaft_depth, const PackedFloat64Array &p_rig) const {
	// Optional pack rig: sink, open/closed arm pitches, open/closed reach factors.
	// Preserve the original five-argument API and result shape for existing callers.
	const double *rig = p_rig.size() >= 5 ? p_rig.ptr() : nullptr;
	PackedFloat64Array out;
	out.resize(rig ? 4 : 3);
	const double lift = clampd(p_lift, 0.0, 1.0);
	const double clamps = clampd(p_clamps, 0.0, 1.0);
	const double work = clampd(p_work_glow, 0.0, 1.0);
	const double arm_c = clamps * clamps * (3.0 - 2.0 * clamps);
	double *w = out.ptrw();
	const double floor_gap = rig ? std::min(0.15, (p_shaft_depth - rig[0]) * 0.5) : 0.15;
	w[0] = lerpd(-p_shaft_depth + floor_gap, rig ? -rig[0] : -15.5, lift) + p_gh;
	w[1] = rig ? lerpd(rig[1], rig[2], arm_c) : lerpd(-1.48, 0.42, arm_c);
	w[2] = lerpd(-1.0, -4.5, work) + p_gh;
	if (rig) {
		w[3] = lerpd(rig[3], rig[4], arm_c);
	}
	return out;
}

static Array pack_vn_arrays(const std::vector<Vector3> &p_verts, const std::vector<Vector3> &p_norms) {
	PackedVector3Array va;
	PackedVector3Array na;
	const int64_t n = (int64_t)p_verts.size();
	va.resize(n);
	na.resize(n);
	if (n > 0) {
		std::copy(p_verts.begin(), p_verts.end(), va.ptrw());
		std::copy(p_norms.begin(), p_norms.end(), na.ptrw());
	}
	Array out;
	out.append(va);
	out.append(na);
	return out;
}

Array EnvironmentNative::rvfx_build_shaft_mesh(double p_shaft_depth) const {
	std::vector<Vector3> verts;
	std::vector<Vector3> norms;
	constexpr int SEGS = 36;
	// Lay out the whole shaft at its authored height before rescaling. Moving
	// just the final ring would fold the last band over itself in shallow silos.
	constexpr float depth = 26.0f;
	const float ys[9] = {0.0f, -1.8f, -5.0f, -8.5f, -12.0f, -15.5f, -19.0f, -22.5f, -depth};
	const Vector3 up(0, 1, 0), down(0, -1, 0);
	for (int i = 0; i < 8; i++) {
		append_ring_band(verts, norms, SEGS, 1.0f, ys[i], 1.0f, ys[i + 1], -1.0f, up);
	}
	append_ring_band(verts, norms, SEGS, 1.0f, -0.02f, 1.18f, -0.02f, -1.0f, up);
	append_ring_band(verts, norms, SEGS, 1.0f, 0.0f, 1.0f, -0.35f, -1.0f, up);
	for (int i = 1; i <= 7; i++) {
		const float ry = ys[i];
		append_ring_band(verts, norms, SEGS, 1.0f, ry + 0.14f, 0.935f, ry + 0.14f, -1.0f, up);
		append_ring_band(verts, norms, SEGS, 0.935f, ry + 0.14f, 0.935f, ry - 0.14f, -1.0f, up);
		append_ring_band(verts, norms, SEGS, 0.935f, ry - 0.14f, 1.0f, ry - 0.14f, -1.0f, down);
	}
	for (int k = 0; k < 6; k++) {
		const double ang = (double)k * TAU_VAL / 6.0 + 0.25;
		const double half_w = 0.045;
		const double a0 = ang - half_w;
		const double a1 = ang + half_w;
		const float c0 = (float)std::cos(a0), s0 = (float)std::sin(a0);
		const float c1 = (float)std::cos(a1), s1 = (float)std::sin(a1);
		const float r_in = 0.955f, r_out = 1.0f;
		const float y_top = -0.3f, y_bot = -depth + 0.4f;
		const Vector3 p_tl(r_in * c0, y_top, r_in * s0);
		const Vector3 p_tr(r_in * c1, y_top, r_in * s1);
		const Vector3 p_br(r_in * c1, y_bot, r_in * s1);
		const Vector3 p_bl(r_in * c0, y_bot, r_in * s0);
		const Vector3 n_in(-(float)std::cos(ang), 0.0f, -(float)std::sin(ang));
		append_quad(verts, norms, p_tl, p_tr, p_br, p_bl, n_in, n_in, n_in);
		const Vector3 p_otl(r_out * c0, y_top, r_out * s0);
		const Vector3 p_obl(r_out * c0, y_bot, r_out * s0);
		const Vector3 nl(-s0, 0.0f, c0);
		append_quad(verts, norms, p_otl, p_tl, p_bl, p_obl, nl, nl, nl);
		const Vector3 p_otr(r_out * c1, y_top, r_out * s1);
		const Vector3 p_obr(r_out * c1, y_bot, r_out * s1);
		const Vector3 nr(s1, 0.0f, -c1);
		append_quad(verts, norms, p_tr, p_otr, p_obr, p_br, nr, nr, nr);
	}
	const Vector3 center(0.0f, -depth + 0.7f, 0.0f);
	for (int k = 0; k < SEGS; k++) {
		const double a0 = (double)k / (double)SEGS * TAU_VAL;
		const double a1 = (double)(k + 1) / (double)SEGS * TAU_VAL;
		const Vector3 p0(1.02f * (float)std::cos(a0), -depth, 1.02f * (float)std::sin(a0));
		const Vector3 p1(1.02f * (float)std::cos(a1), -depth, 1.02f * (float)std::sin(a1));
		Vector3 fn = (p1 - center).cross(p0 - center).normalized();
		if (fn.dot(up) >= 0.0f) {
			norms.push_back(fn); verts.push_back(center);
			norms.push_back(fn); verts.push_back(p0);
			norms.push_back(fn); verts.push_back(p1);
		} else {
			fn = -fn;
			norms.push_back(fn); verts.push_back(center);
			norms.push_back(fn); verts.push_back(p1);
			norms.push_back(fn); verts.push_back(p0);
		}
	}
	const float vertical_scale = (float)std::max(p_shaft_depth, ENV_MIN_DENOM) / depth;
	if (vertical_scale != 1.0f) {
		for (Vector3 &v : verts) {
			v.y *= vertical_scale;
		}
		for (Vector3 &n : norms) {
			n.y /= vertical_scale;
			n.normalize();
		}
	}
	return pack_vn_arrays(verts, norms);
}

Array EnvironmentNative::rvfx_build_elevator_mesh() const {
	std::vector<Vector3> verts;
	std::vector<Vector3> norms;
	constexpr int SEGS = 24;
	append_annulus_ring(verts, norms, SEGS, 0.86f, 0.95f, 0.0f, 0.45f);
	append_annulus_ring(verts, norms, SEGS, 0.86f, 0.95f, 13.4f, 13.85f);
	for (int k = 0; k < 3; k++) {
		const double ang = (double)k * TAU_VAL / 3.0 + 0.25;
		const float c = (float)std::cos(ang);
		const float s = (float)std::sin(ang);
		const float w = 0.055f;
		append_box_seg(verts, norms, Vector3(c * 0.91f - w, 0.45f, s * 0.91f - w),
				Vector3(c * 0.91f + w, 13.4f, s * 0.91f + w));
	}
	return pack_vn_arrays(verts, norms);
}

Array EnvironmentNative::rvfx_build_clamp_arm_mesh() const {
	std::vector<Vector3> verts;
	std::vector<Vector3> norms;
	append_box_seg(verts, norms, Vector3(-0.14f, -0.09f, -0.82f), Vector3(0.14f, 0.09f, 0.02f));
	append_box_seg(verts, norms, Vector3(-0.18f, -0.10f, -1.06f), Vector3(0.18f, 0.10f, -0.78f));
	return pack_vn_arrays(verts, norms);
}

Array EnvironmentNative::rvfx_build_plume_mesh(double p_top_r, double p_bottom_r) const {
	constexpr int SEGS = 24;
	constexpr int RINGS = 12;
	const int64_t total = (int64_t)RINGS * SEGS * 6;
	PackedVector3Array verts;
	PackedVector3Array norms;
	PackedVector2Array uvs;
	verts.resize(total);
	norms.resize(total);
	uvs.resize(total);
	Vector3 *vw = verts.ptrw();
	Vector3 *nw = norms.ptrw();
	Vector2 *uw = uvs.ptrw();
	int64_t idx = 0;
	for (int j = 0; j < RINGS; j++) {
		const double v0 = (double)j / (double)RINGS;
		const double v1 = (double)(j + 1) / (double)RINGS;
		const float r0 = (float)lerpd(p_top_r, p_bottom_r, v0);
		const float r1 = (float)lerpd(p_top_r, p_bottom_r, v1);
		const float y0 = -(float)v0;
		const float y1 = -(float)v1;
		for (int k = 0; k < SEGS; k++) {
			const double u0 = (double)k / (double)SEGS;
			const double u1 = (double)(k + 1) / (double)SEGS;
			const double a0 = u0 * TAU_VAL;
			const double a1 = u1 * TAU_VAL;
			const float c0 = (float)std::cos(a0), s0 = (float)std::sin(a0);
			const float c1 = (float)std::cos(a1), s1 = (float)std::sin(a1);
			const Vector3 n0(c0, 0.0f, s0);
			const Vector3 n1(c1, 0.0f, s1);
			const Vector2 uv00((float)u0, (float)v0);
			const Vector2 uv10((float)u1, (float)v0);
			const Vector2 uv11((float)u1, (float)v1);
			const Vector2 uv01((float)u0, (float)v1);
			const Vector3 p00(r0 * c0, y0, r0 * s0);
			const Vector3 p10(r0 * c1, y0, r0 * s1);
			const Vector3 p11(r1 * c1, y1, r1 * s1);
			const Vector3 p01(r1 * c0, y1, r1 * s0);
			uw[idx] = uv00; nw[idx] = n0; vw[idx] = p00; idx++;
			uw[idx] = uv10; nw[idx] = n1; vw[idx] = p10; idx++;
			uw[idx] = uv11; nw[idx] = n1; vw[idx] = p11; idx++;
			uw[idx] = uv00; nw[idx] = n0; vw[idx] = p00; idx++;
			uw[idx] = uv11; nw[idx] = n1; vw[idx] = p11; idx++;
			uw[idx] = uv01; nw[idx] = n0; vw[idx] = p01; idx++;
		}
	}
	Array out;
	out.append(verts);
	out.append(norms);
	out.append(uvs);
	return out;
}

Array EnvironmentNative::rvfx_build_ring_mesh() const {
	constexpr int SEGS = 36;
	constexpr int RINGS = 4;
	const int64_t total = (int64_t)RINGS * SEGS * 6;
	PackedVector3Array verts;
	PackedVector3Array norms;
	verts.resize(total);
	norms.resize(total);
	Vector3 *vw = verts.ptrw();
	Vector3 *nw = norms.ptrw();
	const Vector3 up(0, 1, 0);
	int64_t idx = 0;
	for (int j = 0; j < RINGS; j++) {
		const float r0 = (float)lerpd(0.18, 1.0, (double)j / (double)RINGS);
		const float r1 = (float)lerpd(0.18, 1.0, (double)(j + 1) / (double)RINGS);
		for (int k = 0; k < SEGS; k++) {
			const double a0 = (double)k / (double)SEGS * TAU_VAL;
			const double a1 = (double)(k + 1) / (double)SEGS * TAU_VAL;
			const float c0 = (float)std::cos(a0), s0 = (float)std::sin(a0);
			const float c1 = (float)std::cos(a1), s1 = (float)std::sin(a1);
			const Vector3 p00(r0 * c0, 0.0f, r0 * s0);
			const Vector3 p10(r0 * c1, 0.0f, r0 * s1);
			const Vector3 p11(r1 * c1, 0.0f, r1 * s1);
			const Vector3 p01(r1 * c0, 0.0f, r1 * s0);
			nw[idx] = up; vw[idx] = p00; idx++;
			nw[idx] = up; vw[idx] = p10; idx++;
			nw[idx] = up; vw[idx] = p11; idx++;
			nw[idx] = up; vw[idx] = p00; idx++;
			nw[idx] = up; vw[idx] = p11; idx++;
			nw[idx] = up; vw[idx] = p01; idx++;
		}
	}
	Array out;
	out.append(verts);
	out.append(norms);
	return out;
}

// --- Ghosts --------------------------------------------------------------------------------------

Array EnvironmentNative::ghost_skin_surface(const PackedVector3Array &p_verts, const PackedVector3Array &p_norms,
		const PackedFloat32Array &p_tangs, const PackedFloat32Array &p_skin,
		const Ref<Image> &p_image) const {
	PackedVector3Array verts = p_verts;
	PackedVector3Array norms = p_norms;
	PackedFloat32Array tangs = p_tangs;
	if (p_image.is_null() || verts.is_empty() || p_skin.is_empty()) {
		Array out;
		out.append(verts);
		out.append(norms);
		out.append(tangs);
		return out;
	}
	const int64_t vn = verts.size();
	const int64_t sn = p_skin.size();
	const int img_w = p_image->get_width();
	const int img_h = p_image->get_height();
	if (img_w <= 0 || img_h <= 0) {
		Array out;
		out.append(verts);
		out.append(norms);
		out.append(tangs);
		return out;
	}
	const bool has_norms = norms.size() == vn;
	const bool has_tangs = tangs.size() == vn * 4;
	Vector3 *vw = verts.ptrw();
	Vector3 *nw = has_norms ? norms.ptrw() : nullptr;
	float *tw = has_tangs ? tangs.ptrw() : nullptr;
	const float *sp = p_skin.ptr();

	for (int64_t v = 0; v < vn; v++) {
		Transform3D m(Basis(Vector3(0, 0, 0), Vector3(0, 0, 0), Vector3(0, 0, 0)), Vector3(0, 0, 0));
		double total = 0.0;
		for (int k = 0; k < 4; k++) {
			const int64_t si = v * 4 + k;
			if (si >= sn) {
				break;
			}
			const double code = (double)sp[si];
			if (!std::isfinite(code) || code < 0.0 || code > 1e9) {
				continue;
			}
			const double w = Math::fposmod(code, 1.0) / 0.999;
			if (!std::isfinite(w) || w <= 0.0) {
				continue;
			}
			const int64_t j64 = (int64_t)std::floor(code);
			if (j64 < 0 || j64 * 3 + 2 >= img_w) {
				continue;
			}
			const int j = (int)j64;
			const Color r0 = p_image->get_pixel(j * 3, 0);
			const Color r1 = p_image->get_pixel(j * 3 + 1, 0);
			const Color r2 = p_image->get_pixel(j * 3 + 2, 0);
			const float fw = (float)w;
			m.basis.set_column(0, m.basis.get_column(0) + Vector3(r0.r, r1.r, r2.r) * fw);
			m.basis.set_column(1, m.basis.get_column(1) + Vector3(r0.g, r1.g, r2.g) * fw);
			m.basis.set_column(2, m.basis.get_column(2) + Vector3(r0.b, r1.b, r2.b) * fw);
			m.origin += Vector3(r0.a, r1.a, r2.a) * fw;
			total += w;
		}
		if (total > 0.0) {
			const float inv_t = 1.0f / (float)total;
			vw[v] = m.xform(vw[v]) * inv_t;
			if (has_norms) {
				Vector3 n = m.basis.xform(nw[v]) * inv_t;
				if (n.length_squared() > 1e-10f) {
					nw[v] = n.normalized();
				}
			}
			if (has_tangs) {
				const int64_t tb = v * 4;
				Vector3 tv = m.basis.xform(Vector3(tw[tb], tw[tb + 1], tw[tb + 2])) * inv_t;
				if (tv.length_squared() > 1e-10f) {
					tv = tv.normalized();
					tw[tb] = tv.x;
					tw[tb + 1] = tv.y;
					tw[tb + 2] = tv.z;
				}
			}
		}
	}
	Array out;
	out.append(verts);
	out.append(norms);
	out.append(tangs);
	return out;
}

PackedFloat32Array EnvironmentNative::ghost_pack_xforms(const TypedArray<Transform3D> &p_xforms) const {
	const int64_t n = p_xforms.size();
	PackedFloat32Array out;
	out.resize(n * 12);
	if (n <= 0) {
		return out;
	}
	float *w = out.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const Transform3D xf = p_xforms[i];
		float *o = w + i * 12;
		o[0] = xf.basis.rows[0][0]; o[1] = xf.basis.rows[0][1]; o[2] = xf.basis.rows[0][2]; o[3] = xf.origin.x;
		o[4] = xf.basis.rows[1][0]; o[5] = xf.basis.rows[1][1]; o[6] = xf.basis.rows[1][2]; o[7] = xf.origin.y;
		o[8] = xf.basis.rows[2][0]; o[9] = xf.basis.rows[2][1]; o[10] = xf.basis.rows[2][2]; o[11] = xf.origin.z;
	}
	return out;
}

int EnvironmentNative::ghost_pipe_mask(const Vector2 &p_pos, bool p_is_heat, const PackedInt32Array &p_map_pos,
		const PackedInt32Array &p_map_kind, const PackedInt32Array &p_map_dir) const {
	const int64_t n = std::min(p_map_pos.size() / 2, std::min(p_map_kind.size(), p_map_dir.size()));
	if (n <= 0) {
		return 0;
	}
	const Vector2i tile((int32_t)std::floor(p_pos.x), (int32_t)std::floor(p_pos.y));
	const Vector2i steps[4] = {Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0)};
	const int32_t *mp = p_map_pos.ptr();
	const int32_t *mk = p_map_kind.ptr();
	const int32_t *md = p_map_dir.ptr();
	int mask = 0;
	for (int d = 0; d < 4; d++) {
		const Vector2i target = tile + steps[d];
		for (int64_t i = 0; i < n; i++) {
			if (mp[i * 2] == target.x && mp[i * 2 + 1] == target.y) {
				// kind: 0=pipe/infinity-pipe, 1=heat-pipe, 2=pipe-to-ground
				const bool other_heat = (mk[i] == 1);
				if (p_is_heat != other_heat) {
					continue;
				}
				if (mk[i] == 2 && md[i] != ((d + 2) % 4) * 4) {
					continue;
				}
				mask |= (1 << d);
				break;
			}
		}
	}
	return mask;
}

// --- RemoteFog -----------------------------------------------------------------------------------

bool EnvironmentNative::fog_chunk_seen(const Vector2i &p_chunk, const Vector2 &p_char_pos, double p_char_rad,
		const PackedInt32Array &p_radars, bool p_robo_ok) const {
	if (char_sees_chunk(p_chunk.x, p_chunk.y, p_char_pos, p_char_rad)) {
		return true;
	}
	const int rcount = (int)(p_radars.size() / 4);
	if (rcount > 0 && radar_contains(p_radars.ptr(), rcount, p_chunk.x, p_chunk.y)) {
		return true;
	}
	return p_robo_ok;
}

PackedByteArray EnvironmentNative::fog_build_mask_from_chunks(const PackedInt32Array &p_chunks,
		const PackedByteArray &p_has_ground, const PackedByteArray &p_robo_ok,
		const Vector2i &p_origin, int p_size, const Vector2 &p_char_pos, double p_char_rad,
		const PackedInt32Array &p_radars) const {
	const int sz = std::max(1, p_size);
	PackedByteArray out;
	out.resize((int64_t)sz * sz);
	uint8_t *w = out.ptrw();
	std::fill(w, w + (int64_t)sz * sz, 0);

	const int64_t n = std::min(p_chunks.size() / 2, std::min(p_has_ground.size(), p_robo_ok.size()));
	const int32_t *cp = p_chunks.ptr();
	const uint8_t *gp = p_has_ground.ptr();
	const uint8_t *rp = p_robo_ok.ptr();
	const int rcount = (int)(p_radars.size() / 4);
	const int32_t *rad_ptr = (rcount > 0) ? p_radars.ptr() : nullptr;

	for (int64_t i = 0; i < n; i++) {
		if (gp[i] == 0) {
			continue;
		}
		const int32_t cx = cp[i * 2];
		const int32_t cy = cp[i * 2 + 1];
		const int lx = cx - p_origin.x;
		const int ly = cy - p_origin.y;
		if (lx < 0 || lx >= sz || ly < 0 || ly >= sz) {
			continue;
		}
		const bool seen = (rp[i] != 0) || char_sees_chunk(cx, cy, p_char_pos, p_char_rad) ||
				(rad_ptr != nullptr && radar_contains(rad_ptr, rcount, cx, cy));
		if (seen) {
			w[(int64_t)ly * sz + lx] = 255;
		}
	}
	return out;
}

PackedByteArray EnvironmentNative::fog_build_mask_fallback(const Vector2i &p_origin, int p_size, const Vector2 &p_char_pos,
		double p_char_rad, const PackedInt32Array &p_radars, const PackedInt32Array &p_robo_chunks) const {
	const int sz = std::max(1, p_size);
	PackedByteArray out;
	out.resize((int64_t)sz * sz);
	uint8_t *w = out.ptrw();
	std::fill(w, w + (int64_t)sz * sz, 0);

	const int rcount = (int)(p_radars.size() / 4);
	const int32_t *rad_ptr = p_radars.ptr();
	for (int r = 0; r < rcount; r++) {
		const int x0 = std::max(0, (int)(rad_ptr[r * 4] - p_origin.x));
		const int y0 = std::max(0, (int)(rad_ptr[r * 4 + 1] - p_origin.y));
		const int x1 = std::min(sz, (int)(rad_ptr[r * 4] + rad_ptr[r * 4 + 2] - p_origin.x));
		const int y1 = std::min(sz, (int)(rad_ptr[r * 4 + 1] + rad_ptr[r * 4 + 3] - p_origin.y));
		for (int y = y0; y < y1; y++) {
			for (int x = x0; x < x1; x++) {
				w[(int64_t)y * sz + x] = 255;
			}
		}
	}

	const int64_t rbn = p_robo_chunks.size() / 2;
	const int32_t *rbp = p_robo_chunks.ptr();
	for (int64_t i = 0; i < rbn; i++) {
		const int lx = rbp[i * 2] - p_origin.x;
		const int ly = rbp[i * 2 + 1] - p_origin.y;
		if (lx >= 0 && lx < sz && ly >= 0 && ly < sz) {
			w[(int64_t)ly * sz + lx] = 255;
		}
	}

	if (p_char_rad >= 0.0) {
		const int reach = (int)std::ceil((p_char_rad + 16.0) / 32.0) + 1;
		const int ccx = (int)std::floor((double)p_char_pos.x / 32.0);
		const int ccy = (int)std::floor((double)p_char_pos.y / 32.0);
		for (int x = ccx - reach; x <= ccx + reach; x++) {
			for (int y = ccy - reach; y <= ccy + reach; y++) {
				const int lx = x - p_origin.x;
				const int ly = y - p_origin.y;
				if (lx >= 0 && lx < sz && ly >= 0 && ly < sz && char_sees_chunk(x, y, p_char_pos, p_char_rad)) {
					w[(int64_t)ly * sz + lx] = 255;
				}
			}
		}
	}
	return out;
}

Dictionary EnvironmentNative::fog_eval_chunks(const PackedInt32Array &p_chunks, const PackedByteArray &p_has_ground,
		const PackedByteArray &p_robo_near, const Vector2 &p_char_pos, double p_char_rad,
		const PackedInt32Array &p_radars) const {
	const int64_t n = std::min(p_chunks.size() / 2, std::min(p_has_ground.size(), p_robo_near.size()));
	PackedByteArray hide_flags;
	hide_flags.resize(n);
	const int32_t *cp = p_chunks.ptr();
	const uint8_t *gp = p_has_ground.ptr();
	const uint8_t *rnp = p_robo_near.ptr();
	uint8_t *hw = hide_flags.ptrw();

	const int rcount = (int)(p_radars.size() / 4);
	const int32_t *rad_ptr = (rcount > 0) ? p_radars.ptr() : nullptr;

	int drawn = 0;
	for (int64_t i = 0; i < n; i++) {
		const int32_t cx = cp[i * 2];
		const int32_t cy = cp[i * 2 + 1];
		const bool robo_self = (rnp[i] & 1) != 0;
		const bool robo_any_nbr = (rnp[i] & 2) != 0;
		const bool self_seen = robo_self || char_sees_chunk(cx, cy, p_char_pos, p_char_rad) ||
				(rad_ptr != nullptr && radar_contains(rad_ptr, rcount, cx, cy));
		if (gp[i] != 0 && self_seen) {
			drawn++;
		}
		bool near_seen = self_seen || robo_any_nbr;
		if (!near_seen) {
			for (int dx = -1; dx <= 1 && !near_seen; dx++) {
				for (int dy = -1; dy <= 1; dy++) {
					if (dx == 0 && dy == 0) {
						continue;
					}
					if (char_sees_chunk(cx + dx, cy + dy, p_char_pos, p_char_rad) ||
							(rad_ptr != nullptr && radar_contains(rad_ptr, rcount, cx + dx, cy + dy))) {
						near_seen = true;
						break;
					}
				}
			}
		}
		hw[i] = near_seen ? 0 : 1;
	}

	Dictionary out;
	out[sn_drawn_] = drawn;
	out[sn_hide_flags_] = hide_flags;
	return out;
}

void EnvironmentNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fp_build_pipe_fluid_mesh"), &EnvironmentNative::fp_build_pipe_fluid_mesh);
	ClassDB::bind_method(D_METHOD("fp_compute_pipe_cavity", "glass_verts", "horizontal", "aabb"),
			&EnvironmentNative::fp_compute_pipe_cavity);
	ClassDB::bind_method(D_METHOD("fp_pack_no_power_icons", "pos", "tops", "icon_size"),
			&EnvironmentNative::fp_pack_no_power_icons);
	ClassDB::bind_method(D_METHOD("fp_build_tank_window_mesh", "frame", "proud", "behind"),
			&EnvironmentNative::fp_build_tank_window_mesh);
	ClassDB::bind_method(D_METHOD("fp_measure_tank_wall", "surfaces", "turn"), &EnvironmentNative::fp_measure_tank_wall);
	ClassDB::bind_method(D_METHOD("fp_pack_tank_windows", "units", "pos", "shapes", "fills", "cols", "clock", "glide"),
			&EnvironmentNative::fp_pack_tank_windows);
	ClassDB::bind_method(D_METHOD("fp_fl_windows_changed", "units", "before", "after"),
			&EnvironmentNative::fp_fl_windows_changed);

	ClassDB::bind_method(D_METHOD("pol_levels", "p", "damage"), &EnvironmentNative::pol_levels);
	ClassDB::bind_method(D_METHOD("pol_clear"), &EnvironmentNative::pol_clear);
	ClassDB::bind_method(D_METHOD("pol_target_count"), &EnvironmentNative::pol_target_count);
	ClassDB::bind_method(D_METHOD("pol_shown_count"), &EnvironmentNative::pol_shown_count);
	ClassDB::bind_method(D_METHOD("pol_has_target", "c"), &EnvironmentNative::pol_has_target);
	ClassDB::bind_method(D_METHOD("pol_handle", "cx", "cy", "w", "values", "damage", "cache_enabled",
			"live_rect", "focus_chunk", "live_clear_radius"), &EnvironmentNative::pol_handle);
	ClassDB::bind_method(D_METHOD("pol_handle_sparse", "values", "damage", "live_rect"),
			&EnvironmentNative::pol_handle_sparse);
	ClassDB::bind_method(D_METHOD("pol_set_chunk", "c", "amount", "damage", "check_live", "live_rect"),
			&EnvironmentNative::pol_set_chunk);
	ClassDB::bind_method(D_METHOD("pol_update_damage", "new_damage"), &EnvironmentNative::pol_update_damage);
	ClassDB::bind_method(D_METHOD("pol_trim_cache", "focus_chunk", "max_chunks"),
			&EnvironmentNative::pol_trim_cache);
	ClassDB::bind_method(D_METHOD("pol_ease", "delta", "ease_sec"), &EnvironmentNative::pol_ease);
	ClassDB::bind_method(D_METHOD("pol_write_grid", "origin", "far_origin", "size", "far_size", "far_cell",
			"aloft_radius", "smog_shown", "want_smog", "far_prev"), &EnvironmentNative::pol_write_grid);
	ClassDB::bind_method(D_METHOD("pol_smog_in_view", "rect"), &EnvironmentNative::pol_smog_in_view);
	ClassDB::bind_method(D_METHOD("pol_view_chunks", "origins", "rays", "low", "pad"),
			&EnvironmentNative::pol_view_chunks);
	ClassDB::bind_method(D_METHOD("pol_sample_at", "point"), &EnvironmentNative::pol_sample_at);
	ClassDB::bind_method(D_METHOD("pol_serialize_raw", "damage"), &EnvironmentNative::pol_serialize_raw);
	ClassDB::bind_method(D_METHOD("pol_deserialize_raw", "buf", "fallback_damage"),
			&EnvironmentNative::pol_deserialize_raw);
	ClassDB::bind_method(D_METHOD("pol_export_raw"), &EnvironmentNative::pol_export_raw);
	ClassDB::bind_method(D_METHOD("pol_import_raw", "raw", "damage"), &EnvironmentNative::pol_import_raw);
	ClassDB::bind_method(D_METHOD("get_pol_smog_chunks"), &EnvironmentNative::get_pol_smog_chunks);
	ClassDB::bind_method(D_METHOD("get_pol_smog_bounds"), &EnvironmentNative::get_pol_smog_bounds);

	ClassDB::bind_method(D_METHOD("rkt_ignition_at", "t", "ignite_after", "engine_start"),
			&EnvironmentNative::rkt_ignition_at);
	ClassDB::bind_method(D_METHOD("rkt_climb_at", "t", "climb_scale", "climb_power"),
			&EnvironmentNative::rkt_climb_at);
	ClassDB::bind_method(D_METHOD("rkt_step_launch", "t", "delta", "driven", "driven_h", "driven_ign", "params"),
			&EnvironmentNative::rkt_step_launch);
	ClassDB::bind_method(D_METHOD("rkt_step_silo", "phase", "prev_phase", "since", "keep", "glow", "ember",
			"shock", "lift", "clamps", "work_glow", "rise_p", "launching", "delta", "params"),
			&EnvironmentNative::rkt_step_silo);
	ClassDB::bind_method(D_METHOD("rkt_pack_asteroid_chunks", "pos", "vel", "off", "phase", "held",
			"dt", "t", "scale", "height", "settle", "mm_cap"), &EnvironmentNative::rkt_pack_asteroid_chunks);
	ClassDB::bind_method(D_METHOD("rkt_pack_passing", "pos", "size", "phase", "slot", "caps", "params", "camera"),
			&EnvironmentNative::rkt_pack_passing);
	ClassDB::bind_method(D_METHOD("rkt_deck_rect", "ids", "kinds", "size"), &EnvironmentNative::rkt_deck_rect);

	ClassDB::bind_method(D_METHOD("rvfx_reset"), &EnvironmentNative::rvfx_reset);
	ClassDB::bind_method(D_METHOD("rvfx_smoke_count"), &EnvironmentNative::rvfx_smoke_count);
	ClassDB::bind_method(D_METHOD("rvfx_spark_count"), &EnvironmentNative::rvfx_spark_count);
	ClassDB::bind_method(D_METHOD("rvfx_emit_smoke", "pos", "vel", "size0", "size1", "life", "color",
			"heat", "drag", "rise", "spin_rate", "seed", "spin", "spin_vel", "capacity"),
			&EnvironmentNative::rvfx_emit_smoke);
	ClassDB::bind_method(D_METHOD("rvfx_emit_spark", "pos", "vel", "life", "color", "width", "drag", "capacity"),
			&EnvironmentNative::rvfx_emit_spark);
	ClassDB::bind_method(D_METHOD("rvfx_step_smoke", "delta", "capacity"), &EnvironmentNative::rvfx_step_smoke);
	ClassDB::bind_method(D_METHOD("rvfx_step_sparks", "delta", "capacity"), &EnvironmentNative::rvfx_step_sparks);
	ClassDB::bind_method(D_METHOD("rvfx_pack_beacons", "pos", "col", "gh", "capacity"),
			&EnvironmentNative::rvfx_pack_beacons);
	ClassDB::bind_method(D_METHOD("get_rvfx_smoke_buf"), &EnvironmentNative::get_rvfx_smoke_buf);
	ClassDB::bind_method(D_METHOD("get_rvfx_spark_buf"), &EnvironmentNative::get_rvfx_spark_buf);
	ClassDB::bind_method(D_METHOD("get_rvfx_beacon_buf"), &EnvironmentNative::get_rvfx_beacon_buf);
	ClassDB::bind_method(D_METHOD("rvfx_plume_params", "throttle", "climbed", "flicker"),
			&EnvironmentNative::rvfx_plume_params);
	ClassDB::bind_method(D_METHOD("rvfx_silo_kinematics", "lift", "clamps", "work_glow", "gh", "shaft_depth", "rig"),
			&EnvironmentNative::rvfx_silo_kinematics, DEFVAL(PackedFloat64Array()));
	ClassDB::bind_method(D_METHOD("rvfx_build_shaft_mesh", "shaft_depth"), &EnvironmentNative::rvfx_build_shaft_mesh);
	ClassDB::bind_method(D_METHOD("rvfx_build_elevator_mesh"), &EnvironmentNative::rvfx_build_elevator_mesh);
	ClassDB::bind_method(D_METHOD("rvfx_build_clamp_arm_mesh"), &EnvironmentNative::rvfx_build_clamp_arm_mesh);
	ClassDB::bind_method(D_METHOD("rvfx_build_plume_mesh", "top_r", "bottom_r"),
			&EnvironmentNative::rvfx_build_plume_mesh);
	ClassDB::bind_method(D_METHOD("rvfx_build_ring_mesh"), &EnvironmentNative::rvfx_build_ring_mesh);

	ClassDB::bind_method(D_METHOD("ghost_skin_surface", "verts", "norms", "tangs", "skin", "image"),
			&EnvironmentNative::ghost_skin_surface);
	ClassDB::bind_method(D_METHOD("ghost_pack_xforms", "xforms"), &EnvironmentNative::ghost_pack_xforms);
	ClassDB::bind_method(D_METHOD("ghost_pipe_mask", "pos", "is_heat", "map_pos", "map_kind", "map_dir"),
			&EnvironmentNative::ghost_pipe_mask);

	ClassDB::bind_method(D_METHOD("fog_chunk_seen", "chunk", "char_pos", "char_rad", "radars", "robo_ok"),
			&EnvironmentNative::fog_chunk_seen);
	ClassDB::bind_method(D_METHOD("fog_build_mask_from_chunks", "chunks", "has_ground", "robo_ok", "origin",
			"size", "char_pos", "char_rad", "radars"), &EnvironmentNative::fog_build_mask_from_chunks);
	ClassDB::bind_method(D_METHOD("fog_build_mask_fallback", "origin", "size", "char_pos", "char_rad",
			"radars", "robo_chunks"), &EnvironmentNative::fog_build_mask_fallback);
	ClassDB::bind_method(D_METHOD("fog_eval_chunks", "chunks", "has_ground", "robo_near", "char_pos",
			"char_rad", "radars"), &EnvironmentNative::fog_eval_chunks);
}
