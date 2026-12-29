// SPDX-License-Identifier: GPL-3.0-or-later
// DistantHorizonNative: C++ hot loops for distant_horizon.gd, lod_data.gd, behind_cull.gd, view_priority.gd.
#include "distant_horizon_native.h"

#include "far_shore.h"

#include <godot_cpp/classes/camera3d.hpp>
#include <godot_cpp/classes/geometry2d.hpp>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/classes/viewport.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/plane.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

using namespace godot;

namespace {

constexpr int DH_CHUNK = 32;
constexpr int SECTION_CHUNKS[5] = { 4, 8, 16, 32, 64 };
constexpr int LOD_CACHE_REGION = 16;

constexpr int DETAIL_FULL = 0;
constexpr int LOD_SUB_BATCH = 64;
constexpr int LOD_SUB_BATCH_COARSE = 256;

constexpr int SCAN_UNSATISFIED = 1;
constexpr int SCAN_MISSING_NULL = 2;
constexpr int SCAN_PENDING_CACHE = 4;
constexpr int SCAN_BATCH_CAP = 8;

constexpr double PI_D = 3.14159265358979323846;

inline int floor_div(int a, int b) {
	int q = a / b;
	int r = a % b;
	if (r != 0 && ((r < 0) != (b < 0))) {
		q -= 1;
	}
	return q;
}

inline int posmod_int(int a, int m) {
	int r = a % m;
	return r < 0 ? r + m : r;
}

inline int clampi(int v, int lo, int hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline double clampd(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline double deg_to_rad_d(double deg) {
	return deg * (PI_D / 180.0);
}

inline double rad_to_deg_d(double rad) {
	return rad * (180.0 / PI_D);
}

inline bool is_finite_num(const Variant &v, int64_t *out_int = nullptr) {
	Variant::Type t = v.get_type();
	if (t == Variant::INT) {
		if (out_int) {
			*out_int = (int64_t)v;
		}
		return true;
	}
	if (t == Variant::FLOAT) {
		double d = (double)v;
		if (!std::isfinite(d)) {
			return false;
		}
		if (out_int) {
			*out_int = (int64_t)d;
		}
		return true;
	}
	return false;
}

struct Vec2iHash {
	size_t operator()(const Vector2i &v) const noexcept {
		uint64_t x = (uint32_t)v.x;
		uint64_t y = (uint32_t)v.y;
		uint64_t h = (x * 0x9e3779b97f4a7c15ULL) ^ (y * 0xbf58476d1ce4e5b9ULL);
		h ^= h >> 30;
		h *= 0xbf58476d1ce4e5b9ULL;
		h ^= h >> 27;
		return (size_t)h;
	}
};

struct Vec3iHash {
	size_t operator()(const Vector3i &v) const noexcept {
		uint64_t x = (uint32_t)v.x;
		uint64_t y = (uint32_t)v.y;
		uint64_t z = (uint32_t)v.z;
		uint64_t h = (x * 0x9e3779b97f4a7c15ULL) ^ (y * 0xbf58476d1ce4e5b9ULL) ^ (z * 0x94d049bb133111ebULL);
		h ^= h >> 30;
		return (size_t)h;
	}
};

inline bool tile_beats(int32_t a, int32_t b) {
	if (b <= 0 && a > 0) {
		return true;
	}
	if (a <= 0 && b > 0) {
		return false;
	}
	return a < b;
}

Array run_bake_chunk(int cx, int cy, int target_res, const PackedInt32Array &tile_ids,
		const int32_t *pids_ptr, const Vector2 *pos_ptr, const int32_t *dirs_ptr, int ent_count,
		const PackedByteArray &proto_cat, const PackedByteArray &proto_prio,
		const PackedByteArray &proto_glow, const PackedByteArray &proto_hint,
		const PackedFloat32Array &proto_box) {
	if (!(target_res == 2 || target_res == 4 || target_res == 8 || target_res == 16 || target_res == 32)) {
		return Array();
	}
	if (tile_ids.size() != DH_CHUNK * DH_CHUNK) {
		return Array();
	}
	const int n = DH_CHUNK / target_res;
	const int total = n * n;

	PackedInt32Array out_tiles;
	PackedInt32Array out_protos;
	PackedByteArray out_flags;
	out_tiles.resize(total);
	out_protos.resize(total);
	out_flags.resize(total);

	const int32_t *t_in = tile_ids.ptr();
	int32_t *t_out = out_tiles.ptrw();
	int32_t *p_out = out_protos.ptrw();
	uint8_t *f_out = out_flags.ptrw();
	std::memset(p_out, 0, sizeof(int32_t) * (size_t)total);
	std::memset(f_out, 0, sizeof(uint8_t) * (size_t)total);

	// 1. Tile downsampling: mode per (gx, gy) cell with tile_beats tie-breaker.
	std::vector<std::pair<int32_t, int>> counts;
	counts.reserve(32);
	for (int gy = 0; gy < n; gy++) {
		const int y0 = gy * target_res;
		for (int gx = 0; gx < n; gx++) {
			const int x0 = gx * target_res;
			counts.clear();
			int32_t best_tid = 0;
			int best_cnt = -1;
			for (int dy = 0; dy < target_res; dy++) {
				const int row = (y0 + dy) * DH_CHUNK + x0;
				for (int dx = 0; dx < target_res; dx++) {
					const int32_t tid = t_in[row + dx];
					int cnt = 1;
					bool found = false;
					for (size_t k = 0; k < counts.size(); k++) {
						if (counts[k].first == tid) {
							cnt = ++counts[k].second;
							found = true;
							break;
						}
					}
					if (!found) {
						counts.push_back({ tid, 1 });
					}
					if (cnt > best_cnt || (cnt == best_cnt && tile_beats(tid, best_tid))) {
						best_cnt = cnt;
						best_tid = tid;
					}
				}
			}
			t_out[gy * n + gx] = best_tid;
		}
	}

	if (ent_count <= 0) {
		Array ret;
		ret.resize(3);
		ret[0] = out_tiles;
		ret[1] = out_protos;
		ret[2] = out_flags;
		return ret;
	}

	const int proto_n = proto_cat.size();
	const uint8_t *cat_p = proto_cat.ptr();
	const uint8_t *prio_p = proto_prio.ptr();
	const uint8_t *glow_p = proto_glow.ptr();
	const uint8_t *hint_p = proto_hint.ptr();
	const float *box_p = proto_box.ptr();
	const bool box_ok = proto_box.size() >= proto_n * 4 && proto_prio.size() >= proto_n
			&& proto_glow.size() >= proto_n && proto_hint.size() >= proto_n;
	if (!box_ok || proto_n <= 0) {
		Array ret;
		ret.resize(3);
		ret[0] = out_tiles;
		ret[1] = out_protos;
		ret[2] = out_flags;
		return ret;
	}

	const double cell_area = (double)(target_res * target_res);
	std::vector<float> cov_sum((size_t)total, 0.0f);
	std::vector<uint8_t> max_glow((size_t)total, 0);
	std::vector<uint8_t> best_prio((size_t)total, 0);
	std::vector<float> best_area((size_t)total, 0.0f);
	std::vector<uint8_t> best_hint((size_t)total, 0);
	std::vector<std::vector<std::pair<int32_t, double>>> proto_areas((size_t)total);

	const float origin_x = (float)(cx * DH_CHUNK);
	const float origin_y = (float)(cy * DH_CHUNK);
	const double res_d = (double)target_res;

	for (int ei = 0; ei < ent_count; ei++) {
		const int32_t pid = pids_ptr[ei];
		if (pid <= 0 || pid >= proto_n) {
			continue;
		}
		const uint8_t cat = cat_p[pid];
		if (cat == 0) {
			continue;
		}
		const uint8_t prio = prio_p[pid];
		const uint8_t glow = glow_p[pid];
		const uint8_t hint = hint_p[pid];

		const float ax = box_p[pid * 4 + 0];
		const float ay = box_p[pid * 4 + 1];
		const float bx = box_p[pid * 4 + 2];
		const float by = box_p[pid * 4 + 3];
		float qax = ax, qay = ay, qbx = bx, qby = by;
		const int rot = posmod_int((int)std::llround((double)dirs_ptr[ei] / 4.0), 4);
		if (rot == 1) {
			qax = -by;
			qay = ax;
			qbx = -ay;
			qby = bx;
		} else if (rot == 2) {
			qax = -bx;
			qay = -by;
			qbx = -ax;
			qby = -ay;
		} else if (rot == 3) {
			qax = ay;
			qay = -bx;
			qbx = by;
			qby = -ax;
		}

		const Vector2 pos = pos_ptr[ei];
		const float lx0 = pos.x + qax - origin_x;
		const float ly0 = pos.y + qay - origin_y;
		const float lx1 = lx0 + (qbx - qax);
		const float ly1 = ly0 + (qby - qay);

		if ((double)lx1 <= 1e-4 || (double)lx0 >= (double)DH_CHUNK - 1e-4
				|| (double)ly1 <= 1e-4 || (double)ly0 >= (double)DH_CHUNK - 1e-4) {
			continue;
		}
		const int gx0 = clampi((int)std::floor(((double)lx0 + 1e-4) / res_d), 0, n - 1);
		const int gx1 = clampi((int)std::floor(((double)lx1 - 1e-4) / res_d), 0, n - 1);
		const int gy0 = clampi((int)std::floor(((double)ly0 + 1e-4) / res_d), 0, n - 1);
		const int gy1 = clampi((int)std::floor(((double)ly1 - 1e-4) / res_d), 0, n - 1);

		for (int gy = gy0; gy <= gy1; gy++) {
			const double cy0 = (double)(gy * target_res);
			const double cy1 = cy0 + res_d;
			const double oy = std::max(0.0, std::min((double)ly1, cy1) - std::max((double)ly0, cy0));
			if (oy <= 0.0) {
				continue;
			}
			for (int gx = gx0; gx <= gx1; gx++) {
				const double cx0 = (double)(gx * target_res);
				const double cx1 = cx0 + res_d;
				const double ox = std::max(0.0, std::min((double)lx1, cx1) - std::max((double)lx0, cx0));
				const double overlap = ox * oy;
				if (overlap <= 0.0) {
					continue;
				}
				const int idx = gy * n + gx;
				cov_sum[idx] += (float)overlap;
				if (glow > max_glow[idx]) {
					max_glow[idx] = glow;
				}
				auto &vec = proto_areas[idx];
				double acc_area = overlap;
				bool found_p = false;
				for (size_t k = 0; k < vec.size(); k++) {
					if (vec[k].first == pid) {
						vec[k].second += overlap;
						acc_area = vec[k].second;
						found_p = true;
						break;
					}
				}
				if (!found_p) {
					vec.push_back({ pid, overlap });
				}

				const int32_t cur_pid = p_out[idx];
				const uint8_t cur_prio = best_prio[idx];
				const double cur_area = (double)best_area[idx];
				bool wins = prio > cur_prio;
				if (!wins && prio == cur_prio) {
					if (pid == cur_pid) {
						best_area[idx] = (float)acc_area;
					} else if (acc_area > cur_area + 1e-4
							|| (std::abs(acc_area - cur_area) <= 1e-4 && (cur_pid == 0 || pid < cur_pid))) {
						wins = true;
					}
				}
				if (wins) {
					p_out[idx] = pid;
					best_prio[idx] = prio;
					best_area[idx] = (float)acc_area;
					best_hint[idx] = hint;
				}
			}
		}
	}

	for (int idx = 0; idx < total; idx++) {
		if (p_out[idx] == 0) {
			continue;
		}
		const double frac = clampd((double)cov_sum[idx] / cell_area, 0.0, 1.0);
		const int density = clampi((int)std::llround(frac * 15.0), 1, 15);
		f_out[idx] = (uint8_t)((density & 0x0F) | ((max_glow[idx] & 0x03) << 4) | ((best_hint[idx] & 0x03) << 6));
	}

	Array ret;
	ret.resize(3);
	ret[0] = out_tiles;
	ret[1] = out_protos;
	ret[2] = out_flags;
	return ret;
}

inline Vector2 get_vp_size_safe(Camera3D *cam, const Vector2 &fallback_vp) {
	if (fallback_vp.x > 0.0f && fallback_vp.y > 0.0f) {
		return fallback_vp;
	}
	Viewport *vp = cam->get_viewport();
	if (vp != nullptr) {
		Vector2 sz = vp->get_visible_rect().get_size();
		if (sz.x > 0.0f && sz.y > 0.0f) {
			return sz;
		}
	}
	return Vector2(1920.0f, 1080.0f);
}

void build_cone_planes_vec(Camera3D *cam, const Vector2 &vp_size, double far_tiles,
		double pad_deg, double margin, std::vector<Plane> &out_planes) {
	out_planes.clear();
	if (cam == nullptr) {
		return;
	}
	const double aspect = (vp_size.x > 0.0f && vp_size.y > 0.0f) ? ((double)vp_size.x / (double)vp_size.y) : (16.0 / 9.0);
	double vfov_deg = (double)cam->get_fov();
	double ortho_h = (double)cam->get_size();
	if (cam->get_keep_aspect_mode() == Camera3D::KEEP_WIDTH && vp_size.x > 0.0f && vp_size.y > 0.0f) {
		const double r = (double)vp_size.y / (double)vp_size.x;
		vfov_deg = rad_to_deg_d(2.0 * std::atan(std::tan(deg_to_rad_d(vfov_deg) * 0.5) * r));
		ortho_h = ortho_h * r;
	}
	Plane local[6];
	if (cam->get_projection() == Camera3D::PROJECTION_ORTHOGONAL) {
		const float hy = (float)(ortho_h * 0.5 * 1.2 + margin);
		const float hx = (float)(ortho_h * 0.5 * aspect * 1.2 + margin);
		local[0] = Plane(Vector3(1.0f, 0.0f, 0.0f), hx);
		local[1] = Plane(Vector3(-1.0f, 0.0f, 0.0f), hx);
		local[2] = Plane(Vector3(0.0f, 1.0f, 0.0f), hy);
		local[3] = Plane(Vector3(0.0f, -1.0f, 0.0f), hy);
	} else {
		const double vfov_rad = deg_to_rad_d(clampd(vfov_deg, 1.0, 175.0));
		const double pad_rad = deg_to_rad_d(pad_deg);
		const double max_rad = deg_to_rad_d(86.0);
		const double half_v = std::min(vfov_rad * 0.5 + pad_rad, max_rad);
		const double half_h = std::min(std::atan(std::tan(vfov_rad * 0.5) * aspect) + pad_rad, max_rad);
		const float tv = (float)std::tan(half_v);
		const float th = (float)std::tan(half_h);
		const float mf = (float)margin;
		local[0] = Plane(Vector3(1.0f, 0.0f, th).normalized(), mf);
		local[1] = Plane(Vector3(-1.0f, 0.0f, th).normalized(), mf);
		local[2] = Plane(Vector3(0.0f, 1.0f, tv).normalized(), mf);
		local[3] = Plane(Vector3(0.0f, -1.0f, tv).normalized(), mf);
	}
	local[4] = Plane(Vector3(0.0f, 0.0f, 1.0f), (float)(margin - (double)cam->get_near()));
	local[5] = Plane(Vector3(0.0f, 0.0f, -1.0f), (float)(far_tiles + margin));

	const Transform3D xf = cam->get_global_transform()
			* Transform3D(Basis(), Vector3(cam->get_h_offset(), cam->get_v_offset(), 0.0f));
	out_planes.resize(6);
	for (int i = 0; i < 6; i++) {
		out_planes[i] = xf.xform(local[i]);
	}
}

inline bool cone_box_in_view_vec(const std::vector<Plane> &planes, const Vector3 &lo, const Vector3 &hi) {
	for (size_t i = 0; i < planes.size(); i++) {
		const Plane &p = planes[i];
		const Vector3 &n = p.normal;
		const Vector3 nearest(
				n.x > 0.0f ? lo.x : hi.x,
				n.y > 0.0f ? lo.y : hi.y,
				n.z > 0.0f ? lo.z : hi.z);
		if (p.distance_to(nearest) > 0.0f) {
			return false;
		}
	}
	return true;
}

inline Vector2i cull_run_for_row_impl(const PackedVector2Array &hull, int y, const Rect2i &square,
		bool dh_handoff, const Callable &ready_cb) {
	const int hsz = hull.size();
	if (hsz < 4) {
		return Vector2i(-0x3fffffff, 0x3fffffff);
	}
	const float y0 = (float)(y * DH_CHUNK);
	const float y1 = y0 + (float)DH_CHUNK;
	double lo = std::numeric_limits<double>::infinity();
	double hi = -std::numeric_limits<double>::infinity();
	const Vector2 *hp = hull.ptr();
	for (int i = 0; i < hsz - 1; i++) {
		const Vector2 &a = hp[i];
		const Vector2 &b = hp[i + 1];
		if (std::max(a.y, b.y) < y0 || std::min(a.y, b.y) > y1) {
			continue;
		}
		double xa = (double)a.x;
		double xb = (double)b.x;
		if (a.y != b.y) {
			const double dy = (double)b.y - (double)a.y;
			const double t0 = clampd(((double)y0 - (double)a.y) / dy, 0.0, 1.0);
			const double t1 = clampd(((double)y1 - (double)a.y) / dy, 0.0, 1.0);
			xa = (double)a.x + ((double)b.x - (double)a.x) * t0;
			xb = (double)a.x + ((double)b.x - (double)a.x) * t1;
		}
		lo = std::min(lo, std::min(xa, xb));
		hi = std::max(hi, std::max(xa, xb));
	}
	if (lo > hi) {
		return Vector2i(1, 0);
	}
	Vector2i run((int)std::ceil(lo / (double)DH_CHUNK) - 1, (int)std::floor(hi / (double)DH_CHUNK));
	if (square.size.x > 0) {
		const Vector2i full = run;
		const int sy0 = square.position.y;
		const int sy1 = square.position.y + square.size.y;
		const int sq_x0 = square.position.x;
		const int sq_x1 = square.position.x + square.size.x;
		if (y < sy0 || y >= sy1) {
			run = Vector2i(1, 0);
		} else {
			run = Vector2i(std::max(run.x, sq_x0), std::min(run.y, sq_x1 - 1));
		}
		if (dh_handoff && ready_cb.is_valid()) {
			const bool in_row = y >= sy0 && y < sy1;
			const int sx0 = in_row ? sq_x0 : (full.y + 1);
			const int sx1 = in_row ? (sq_x1 - 1) : full.y;
			Vector2i kept(1, 0);
			const int end_left = std::min(sx0, full.y + 1);
			for (int x = full.x; x < end_left; x++) {
				if (!(bool)ready_cb.call(Vector2i(x, y))) {
					kept = (kept.x > kept.y) ? Vector2i(x, x) : Vector2i(std::min(kept.x, x), std::max(kept.y, x));
				}
			}
			const int start_right = std::max(sx1 + 1, full.x);
			for (int x = start_right; x <= full.y; x++) {
				if (!(bool)ready_cb.call(Vector2i(x, y))) {
					kept = (kept.x > kept.y) ? Vector2i(x, x) : Vector2i(std::min(kept.x, x), std::max(kept.y, x));
				}
			}
			if (kept.x <= kept.y) {
				run = (run.x > run.y) ? kept : Vector2i(std::min(run.x, kept.x), std::max(run.y, kept.y));
			}
		}
	}
	return run;
}

inline bool runs_have_impl(const PackedInt32Array &runs, int x) {
	const int n = (int)runs.size() / 2;
	if (n <= 0) {
		return false;
	}
	const int32_t *p = runs.ptr();
	int lo = 0;
	int hi = n - 1;
	while (lo <= hi) {
		const int mid = (lo + hi) >> 1;
		if (x < p[mid * 2]) {
			hi = mid - 1;
		} else if (x >= p[mid * 2 + 1]) {
			lo = mid + 1;
		} else {
			return true;
		}
	}
	return false;
}

inline bool runs_meet_impl(const PackedInt32Array &runs, int a, int b) {
	const int n = (int)runs.size() / 2;
	if (n <= 0) {
		return false;
	}
	const int32_t *p = runs.ptr();
	int lo = 0;
	int hi = n - 1;
	int first = n;
	while (lo <= hi) {
		const int mid = (lo + hi) >> 1;
		if (p[mid * 2 + 1] > a) {
			first = mid;
			hi = mid - 1;
		} else {
			lo = mid + 1;
		}
	}
	return first < n && p[first * 2] < b;
}

inline int snap_res_impl(double cell_tiles) {
	if (cell_tiles <= 2.5) {
		return 2;
	}
	if (cell_tiles <= 4.5) {
		return 4;
	}
	if (cell_tiles <= 8.5) {
		return 8;
	}
	if (cell_tiles <= 16.5) {
		return 16;
	}
	return 32;
}

struct RingSpec {
	Vector3i key;
	int level;
	int sx;
	int sy;
	int sec_chunks;
	double cell_tiles;
	int grid_n;
	int detail_tier;
	Rect2i chunk_rect;
};

void compute_ring_specs(const Vector2i &center_chunk, int radius_chunks, int inner_chunks,
		const String &quality_name, const String &dropoff_name, std::vector<RingSpec> &out) {
	out.clear();
	if (radius_chunks <= 0) {
		return;
	}
	double cell_list[5] = { 4.0, 8.0, 16.0, 32.0, 64.0 };
	int tier_list[5] = { 0, 1, 2, 2, 3 };
	if (quality_name == "minimal") {
		double c[5] = { 8.0, 16.0, 32.0, 64.0, 64.0 };
		int t[5] = { 1, 2, 3, 3, 3 };
		for (int i = 0; i < 5; i++) { cell_list[i] = c[i]; tier_list[i] = t[i]; }
	} else if (quality_name == "low") {
		double c[5] = { 4.0, 16.0, 32.0, 64.0, 64.0 };
		int t[5] = { 0, 1, 2, 3, 3 };
		for (int i = 0; i < 5; i++) { cell_list[i] = c[i]; tier_list[i] = t[i]; }
	} else if (quality_name == "high") {
		double c[5] = { 2.0, 4.0, 8.0, 16.0, 32.0 };
		int t[5] = { 0, 0, 1, 2, 3 };
		for (int i = 0; i < 5; i++) { cell_list[i] = c[i]; tier_list[i] = t[i]; }
	} else if (quality_name == "ultra") {
		double c[5] = { 2.0, 2.0, 4.0, 8.0, 16.0 };
		int t[5] = { 0, 0, 0, 1, 2 };
		for (int i = 0; i < 5; i++) { cell_list[i] = c[i]; tier_list[i] = t[i]; }
	}

	int reach_preset[5] = { 24, 56, 120, 248, 512 };
	if (dropoff_name == "near") {
		int rp[5] = { 16, 40, 88, 192, 512 };
		for (int i = 0; i < 5; i++) reach_preset[i] = rp[i];
	} else if (dropoff_name == "far") {
		int rp[5] = { 36, 84, 168, 320, 512 };
		for (int i = 0; i < 5; i++) reach_preset[i] = rp[i];
	}

	int reaches[5];
	reaches[0] = std::min(std::max(reach_preset[0], inner_chunks), radius_chunks);
	reaches[1] = std::min(std::max(reach_preset[1], reaches[0]), radius_chunks);
	reaches[2] = std::min(std::max(reach_preset[2], reaches[1]), radius_chunks);
	reaches[3] = std::min(std::max(reach_preset[3], reaches[2]), radius_chunks);
	reaches[4] = radius_chunks;

	int last_level = 0;
	for (int l = 1; l < 5; l++) {
		if (reaches[l] > reaches[l - 1]) {
			last_level = l;
		}
	}

	Rect2i prev_cover;
	for (int l = 0; l <= last_level; l++) {
		const int sec = SECTION_CHUNKS[l];
		const int align = (l < last_level) ? SECTION_CHUNKS[l + 1] : sec;
		const int reach = reaches[l];
		Rect2i raw(center_chunk.x - reach, center_chunk.y - reach, reach * 2 + 1, reach * 2 + 1);
		if (l > 0) {
			raw = raw.merge(prev_cover);
		}
		const int x0 = (int)std::floor((double)raw.position.x / (double)align) * align;
		const int y0 = (int)std::floor((double)raw.position.y / (double)align) * align;
		const int x1 = (int)std::ceil((double)(raw.position.x + raw.size.x) / (double)align) * align;
		const int y1 = (int)std::ceil((double)(raw.position.y + raw.size.y) / (double)align) * align;
		const Rect2i cover(x0, y0, x1 - x0, y1 - y0);

		const double ct = cell_list[l];
		const int gn = (int)std::llround((double)(sec * DH_CHUNK) / ct);
		const int dt = tier_list[l];
		const int sx0 = (int)std::floor((double)cover.position.x / (double)sec);
		const int sx1 = (int)std::floor((double)(cover.position.x + cover.size.x) / (double)sec);
		const int sy0 = (int)std::floor((double)cover.position.y / (double)sec);
		const int sy1 = (int)std::floor((double)(cover.position.y + cover.size.y) / (double)sec);

		for (int sy = sy0; sy < sy1; sy++) {
			for (int sx = sx0; sx < sx1; sx++) {
				const Rect2i cr(sx * sec, sy * sec, sec, sec);
				if (l > 0 && prev_cover.encloses(cr)) {
					continue;
				}
				out.push_back({ Vector3i(l, sx, sy), l, sx, sy, sec, ct, gn, dt, cr });
			}
		}
		prev_cover = cover;
	}
}

inline bool section_blocks_obj(Object *st) {
	static const StringName sn_node("node");
	static const StringName sn_has_data("has_data");
	static const StringName sn_built_empty("built_empty");
	static const StringName sn_dirty("dirty");
	static const StringName sn_building("building");
	Variant nv = st->get(sn_node);
	if (nv.get_type() == Variant::OBJECT) {
		if (nv.get_validated_object() != nullptr) {
			return false;
		}
	}
	if (!(bool)st->get(sn_has_data)) {
		return false;
	}
	if ((bool)st->get(sn_built_empty) && !(bool)st->get(sn_dirty) && !(bool)st->get(sn_building)) {
		return false;
	}
	return true;
}

} // namespace

// --- lod_data.gd ---

Array DistantHorizonNative::pack_bake_entities(const Array &ent_values) const {
	static const StringName sn_extra("extra");
	static const StringName sn_proto_id("proto_id");
	static const StringName sn_pos("pos");
	static const StringName sn_dir("dir");

	const int n = ent_values.size();
	std::vector<int32_t> pids;
	std::vector<Vector2> pos_v;
	std::vector<int32_t> dirs;
	pids.reserve((size_t)n);
	pos_v.reserve((size_t)n);
	dirs.reserve((size_t)n);

	for (int i = 0; i < n; i++) {
		const Variant &rv = ent_values[i];
		if (rv.get_type() != Variant::OBJECT) {
			continue;
		}
		Object *rec = rv;
		if (rec == nullptr) {
			continue;
		}
		Variant ev = rec->get(sn_extra);
		if (ev.get_type() == Variant::DICTIONARY) {
			Dictionary ed = ev;
			if (ed.has("gh") || ed.has("tg") || ed.has("hid")) {
				continue;
			}
		}
		int64_t pid = 0;
		is_finite_num(rec->get(sn_proto_id), &pid);
		if (pid <= 0) {
			continue;
		}
		Variant pv = rec->get(sn_pos);
		Vector2 p = (pv.get_type() == Variant::VECTOR2) ? (Vector2)pv : Vector2();
		int64_t dir = 0;
		is_finite_num(rec->get(sn_dir), &dir);
		pids.push_back((int32_t)pid);
		pos_v.push_back(p);
		dirs.push_back((int32_t)dir);
	}

	PackedInt32Array out_pids;
	PackedVector2Array out_pos;
	PackedInt32Array out_dirs;
	const int cnt = (int)pids.size();
	if (cnt > 0) {
		out_pids.resize(cnt);
		out_pos.resize(cnt);
		out_dirs.resize(cnt);
		std::memcpy(out_pids.ptrw(), pids.data(), sizeof(int32_t) * (size_t)cnt);
		std::memcpy(out_pos.ptrw(), pos_v.data(), sizeof(Vector2) * (size_t)cnt);
		std::memcpy(out_dirs.ptrw(), dirs.data(), sizeof(int32_t) * (size_t)cnt);
	}
	Array ret;
	ret.resize(3);
	ret[0] = out_pids;
	ret[1] = out_pos;
	ret[2] = out_dirs;
	return ret;
}

Array DistantHorizonNative::pack_bake_entities_dict(const Dictionary &entities) const {
	if (entities.is_empty()) {
		Array ret;
		ret.resize(3);
		ret[0] = PackedInt32Array();
		ret[1] = PackedVector2Array();
		ret[2] = PackedInt32Array();
		return ret;
	}
	return pack_bake_entities(entities.values());
}

Array DistantHorizonNative::bake_chunk_packed(int cx, int cy, int target_res, const PackedInt32Array &tile_ids,
		const PackedInt32Array &ent_pids, const PackedVector2Array &ent_pos,
		const PackedInt32Array &ent_dirs, const PackedByteArray &proto_cat,
		const PackedByteArray &proto_prio, const PackedByteArray &proto_glow,
		const PackedByteArray &proto_hint, const PackedFloat32Array &proto_box) const {
	const int cnt = std::min({ (int)ent_pids.size(), (int)ent_pos.size(), (int)ent_dirs.size() });
	return run_bake_chunk(cx, cy, target_res, tile_ids,
			cnt > 0 ? ent_pids.ptr() : nullptr,
			cnt > 0 ? ent_pos.ptr() : nullptr,
			cnt > 0 ? ent_dirs.ptr() : nullptr,
			cnt, proto_cat, proto_prio, proto_glow, proto_hint, proto_box);
}

PackedInt32Array DistantHorizonNative::bake_tiles(int target_res, const Array &around, const PackedByteArray &kind_of) const {
	PackedInt32Array out;
	if (!(target_res == 2 || target_res == 4 || target_res == 8) || around.size() != 9) {
		return out;
	}
	PackedInt32Array arrs[9];
	const int32_t *ptrs[9] = {};
	for (int i = 0; i < 9; i++) {
		arrs[i] = around[i];
		if (arrs[i].size() == DH_CHUNK * DH_CHUNK) {
			ptrs[i] = arrs[i].ptr();
		}
	}
	if (ptrs[4] == nullptr) {
		return out;
	}
	const uint8_t *kinds = kind_of.ptr();
	const int64_t n_kinds = kind_of.size();
	FarShore shore(target_res, ptrs, kinds, n_kinds);
	const int n = DH_CHUNK / target_res;
	out.resize(n * n);
	int32_t *w = out.ptrw();
	std::vector<std::pair<int32_t, int>> counts;
	counts.reserve(32);
	for (int gy = 0; gy < n; gy++) {
		for (int gx = 0; gx < n; gx++) {
			counts.clear();
			// [0] of any tile, [1] of the kind that shows.
			int32_t best_tid[2] = { 0, 0 };
			int best_cnt[2] = { -1, -1 };
			bool seen[2] = { false, false };
			const uint8_t shows = shore.cell(gx, gy);
			for (int i = 0; i < target_res * target_res; i++) {
				const int32_t tid = ptrs[4][(gy * target_res + i / target_res) * DH_CHUNK + gx * target_res + i % target_res];
				const uint8_t kind = tid >= 0 && tid < n_kinds ? kinds[tid] : FarShore::LAND;
				if (kind <= FarShore::WATER) {
					seen[kind] = true;
				}
				int cnt = 1;
				bool found = false;
				for (std::pair<int32_t, int> &c : counts) {
					if (c.first == tid) {
						cnt = ++c.second;
						found = true;
						break;
					}
				}
				if (!found) {
					counts.push_back({ tid, 1 });
				}
				for (int k = 0; k < (kind == shows ? 2 : 1); k++) {
					if (cnt > best_cnt[k] || (cnt == best_cnt[k] && tile_beats(tid, best_tid[k]))) {
						best_cnt[k] = cnt;
						best_tid[k] = tid;
					}
				}
			}
			w[gy * n + gx] = best_tid[seen[0] && seen[1] ? 1 : 0];
		}
	}
	return out;
}

Array DistantHorizonNative::bake_chunk_dict(int cx, int cy, int target_res, const PackedInt32Array &tile_ids,
		const Dictionary &entities, const PackedByteArray &proto_cat,
		const PackedByteArray &proto_prio, const PackedByteArray &proto_glow,
		const PackedByteArray &proto_hint, const PackedFloat32Array &proto_box) const {
	if (entities.is_empty()) {
		return run_bake_chunk(cx, cy, target_res, tile_ids, nullptr, nullptr, nullptr, 0,
				proto_cat, proto_prio, proto_glow, proto_hint, proto_box);
	}
	const StringName sn_extra("extra");
	const StringName sn_proto_id("proto_id");
	const StringName sn_pos("pos");
	const StringName sn_dir("dir");

	Array vals = entities.values();
	const int n = vals.size();
	std::vector<int32_t> pids;
	std::vector<Vector2> pos_v;
	std::vector<int32_t> dirs;
	pids.reserve((size_t)n);
	pos_v.reserve((size_t)n);
	dirs.reserve((size_t)n);

	for (int i = 0; i < n; i++) {
		const Variant &rv = vals[i];
		if (rv.get_type() != Variant::OBJECT) {
			continue;
		}
		Object *rec = rv;
		if (rec == nullptr) {
			continue;
		}
		Variant ev = rec->get(sn_extra);
		if (ev.get_type() == Variant::DICTIONARY) {
			Dictionary ed = ev;
			if (ed.has("gh") || ed.has("tg") || ed.has("hid")) {
				continue;
			}
		}
		int64_t pid = 0;
		if (!is_finite_num(rec->get(sn_proto_id), &pid) || pid <= 0) {
			continue;
		}
		Variant pv = rec->get(sn_pos);
		Vector2 p = (pv.get_type() == Variant::VECTOR2) ? (Vector2)pv : Vector2();
		int64_t dir = 0;
		is_finite_num(rec->get(sn_dir), &dir);
		pids.push_back((int32_t)pid);
		pos_v.push_back(p);
		dirs.push_back((int32_t)dir);
	}
	const int cnt = (int)pids.size();
	return run_bake_chunk(cx, cy, target_res, tile_ids,
			cnt > 0 ? pids.data() : nullptr,
			cnt > 0 ? pos_v.data() : nullptr,
			cnt > 0 ? dirs.data() : nullptr,
			cnt, proto_cat, proto_prio, proto_glow, proto_hint, proto_box);
}

// --- view_priority.gd ---

PackedByteArray DistantHorizonNative::view_choose(const PackedFloat32Array &dists,
		const PackedByteArray &models, int cap, double slack) const {
	const int n = dists.size();
	PackedByteArray want;
	want.resize(n);
	if (n <= 0) {
		return want;
	}
	const float inf_f = std::numeric_limits<float>::infinity();
	const float *dp = dists.ptr();
	const uint8_t *mp = models.ptr();
	const int mn = models.size();
	uint8_t *wp = want.ptrw();

	std::vector<float> finite;
	finite.reserve((size_t)n);
	for (int i = 0; i < n; i++) {
		if (dp[i] < inf_f) {
			finite.push_back(dp[i]);
		}
	}
	double limit = std::numeric_limits<double>::infinity();
	if (cap < (int)finite.size()) {
		if (cap > 0) {
			std::nth_element(finite.begin(), finite.begin() + (cap - 1), finite.end());
			limit = (double)finite[(size_t)(cap - 1)];
		} else {
			limit = -1.0;
		}
	}
	const double keep = (std::isinf(limit) || limit < 0.0)
			? limit
			: std::pow(std::sqrt(limit) + slack, 2.0);
	for (int i = 0; i < n; i++) {
		const float d = dp[i];
		const bool has_model = (i < mn && mp[i] == 1);
		const double thresh = has_model ? keep : limit;
		wp[i] = (d < inf_f && (double)d <= thresh) ? 1 : 0;
	}
	return want;
}

Array DistantHorizonNative::cone_planes(Object *cam_obj, const Vector2 &vp_size,
		double far_tiles, double pad_deg, double margin) const {
	Camera3D *cam = Object::cast_to<Camera3D>(cam_obj);
	Array out;
	if (cam == nullptr) {
		return out;
	}
	std::vector<Plane> planes;
	build_cone_planes_vec(cam, vp_size, far_tiles, pad_deg, margin, planes);
	out.resize((int)planes.size());
	for (size_t i = 0; i < planes.size(); i++) {
		out[(int)i] = planes[i];
	}
	return out;
}

Array DistantHorizonNative::cone_chunks(Object *cam_obj, const Vector2 &vp_size,
		const Array &ring_offsets, int cone_r, int max_subs, int collar,
		const Vector2 &base_yr, bool per_chunk,
		const Vector2i &g_b0, const Vector2i &g_n, const PackedFloat32Array &g_range,
		bool fading, bool p_on, const Vector2i &p_b0, const Vector2i &p_n,
		const PackedFloat32Array &p_range, const Vector2i &lead) const {
	Array out;
	Camera3D *cam = Object::cast_to<Camera3D>(cam_obj);
	if (cam == nullptr || cone_r < 0 || max_subs <= 0) {
		return out;
	}
	const Vector3 cam_pos = cam->get_global_position();
	const Vector2i cam_chunk(
			(int)std::floor((double)cam_pos.x / 32.0),
			(int)std::floor((double)cam_pos.z / 32.0));
	const double far_tiles = ((double)cone_r + 1.0) * 32.0 + std::max((double)cam_pos.y, 0.0) * 1.5;
	std::vector<Plane> planes;
	build_cone_planes_vec(cam, vp_size, far_tiles, 12.0, 32.0, planes);

	const int max_d2 = (int)std::floor(((double)cone_r + 0.5) * ((double)cone_r + 0.5));
	const int r_cnt = ring_offsets.size();
	const float *gr_p = g_range.ptr();
	const int gr_sz = g_range.size();
	const float *pr_p = p_range.ptr();
	const int pr_sz = p_range.size();
	const bool has_lead = (lead.x != 0 || lead.y != 0);

	for (int i = 0; i < r_cnt; i++) {
		const Vector2i off = ring_offsets[i];
		const Vector2i c = cam_chunk + off;
		if (std::max(std::abs(off.x), std::abs(off.y)) <= collar) {
			out.append(c);
		} else {
			if (off.x * off.x + off.y * off.y > max_d2) {
				continue;
			}
			if (has_lead && std::max(std::abs(off.x - lead.x), std::abs(off.y - lead.y)) <= 1) {
				out.append(c);
			} else {
				Vector2 yr = base_yr;
				if (per_chunk) {
					// GroundHeight.lift_range_in for Rect2(c.x*32, c.y*32, 32, 32) with BLOCK=32:
					// single block (c.x, c.y) since floor(c*32/32)=c and floor((c*32+31.999)/32)=c.
					double lo = std::numeric_limits<double>::infinity();
					double hi = -std::numeric_limits<double>::infinity();
					const int lx = c.x - g_b0.x;
					const int lz = c.y - g_b0.y;
					if (lx < 0 || lz < 0 || lx >= g_n.x || lz >= g_n.y) {
						lo = std::min(lo, 0.0);
						hi = std::max(hi, 0.0);
					} else {
						const int k = (lz * g_n.x + lx) * 2;
						if (k + 1 < gr_sz) {
							lo = std::min(lo, (double)gr_p[k]);
							hi = std::max(hi, (double)gr_p[k + 1]);
						}
					}
					if (fading) {
						const int plx = c.x - p_b0.x;
						const int plz = c.y - p_b0.y;
						if (!p_on || plx < 0 || plz < 0 || plx >= p_n.x || plz >= p_n.y) {
							lo = std::min(lo, 0.0);
							hi = std::max(hi, 0.0);
						} else {
							const int kp = (plz * p_n.x + plx) * 2;
							if (kp + 1 < pr_sz) {
								lo = std::min(lo, (double)pr_p[kp]);
								hi = std::max(hi, (double)pr_p[kp + 1]);
							}
						}
					}
					const double rlo = std::floor(lo / 0.5) * 0.5;
					const double rhi = std::ceil(hi / 0.5) * 0.5;
					yr = Vector2((float)(-32.0 + rlo), (float)(64.0 + rhi));
				}
				const Vector3 lo((float)(c.x * 32), yr.x, (float)(c.y * 32));
				const Vector3 hi((float)((c.x + 1) * 32), yr.y, (float)((c.y + 1) * 32));
				if (cone_box_in_view_vec(planes, lo, hi)) {
					out.append(c);
				}
			}
		}
		if (out.size() >= max_subs) {
			break;
		}
	}
	return out;
}

Array DistantHorizonNative::ground_slab_points(Object *cam_obj, double max_far,
		double y_lo, double y_hi) const {
	Array out;
	Camera3D *cam = Object::cast_to<Camera3D>(cam_obj);
	if (cam == nullptr) {
		return out;
	}
	const Vector2 size = get_vp_size_safe(cam, Vector2());
	const Vector2 samples[6] = {
		Vector2(0.0f, 0.0f),
		Vector2(size.x * 0.5f, 0.0f),
		Vector2(size.x, 0.0f),
		Vector2(0.0f, size.y),
		Vector2(size.x * 0.5f, size.y),
		size
	};
	const double near_d = std::max((double)cam->get_near(), 0.05);
	const double far_lim = std::max(max_far, near_d);
	out.resize(12);
	for (int i = 0; i < 6; i++) {
		const Vector3 ro = cam->project_ray_origin(samples[i]);
		const Vector3 rd = cam->project_ray_normal(samples[i]);
		double t0 = near_d;
		double t1 = far_lim;
		if ((double)rd.y < -1e-4 && (double)ro.y > y_lo) {
			const double t_top = ((double)ro.y <= y_hi) ? near_d : ((y_hi - (double)ro.y) / (double)rd.y);
			const double t_bot = (y_lo - (double)ro.y) / (double)rd.y;
			t0 = clampd(t_top, near_d, far_lim);
			t1 = clampd(t_bot, t0, far_lim);
		}
		const Vector3 p0 = ro + rd * (float)t0;
		const Vector3 p1 = ro + rd * (float)t1;
		Array pair0;
		pair0.resize(2);
		pair0[0] = Vector2(p0.x, p0.z);
		pair0[1] = t0;
		out[i * 2] = pair0;

		Array pair1;
		pair1.resize(2);
		pair1[0] = Vector2(p1.x, p1.z);
		pair1[1] = t1;
		out[i * 2 + 1] = pair1;
	}
	return out;
}

Rect2 DistantHorizonNative::ground_view_rect(Object *cam_obj, double max_far, double pad,
		double y_lo, double y_hi) const {
	Camera3D *cam = Object::cast_to<Camera3D>(cam_obj);
	if (cam == nullptr) {
		return Rect2();
	}
	const Vector2 size = get_vp_size_safe(cam, Vector2());
	const Vector2 samples[6] = {
		Vector2(0.0f, 0.0f),
		Vector2(size.x * 0.5f, 0.0f),
		Vector2(size.x, 0.0f),
		Vector2(0.0f, size.y),
		Vector2(size.x * 0.5f, size.y),
		size
	};
	const double near_d = std::max((double)cam->get_near(), 0.05);
	const double far_lim = std::max(max_far, near_d);
	Rect2 r;
	bool first = true;
	for (int i = 0; i < 6; i++) {
		const Vector3 ro = cam->project_ray_origin(samples[i]);
		const Vector3 rd = cam->project_ray_normal(samples[i]);
		double t0 = near_d;
		double t1 = far_lim;
		if ((double)rd.y < -1e-4 && (double)ro.y > y_lo) {
			const double t_top = ((double)ro.y <= y_hi) ? near_d : ((y_hi - (double)ro.y) / (double)rd.y);
			const double t_bot = (y_lo - (double)ro.y) / (double)rd.y;
			t0 = clampd(t_top, near_d, far_lim);
			t1 = clampd(t_bot, t0, far_lim);
		}
		const Vector3 p0 = ro + rd * (float)t0;
		const Vector3 p1 = ro + rd * (float)t1;
		const Vector2 v0(p0.x, p0.z);
		const Vector2 v1(p1.x, p1.z);
		if (first) {
			r = Rect2(v0, Vector2());
			first = false;
		} else {
			r = r.expand(v0);
		}
		r = r.expand(v1);
	}
	if (pad != 0.0) {
		r = r.grow((float)pad);
	}
	return r;
}

// --- behind_cull.gd ---

PackedVector2Array DistantHorizonNative::cull_outline(Object *cam_obj, const Vector2i &focus_chunk,
		int loaded_reach, bool tight_cull, double y_lo, double y_hi, const Vector2 &focus_pos,
		const PackedVector2Array &shadow_outline, bool has_fpos) const {
	Camera3D *cam = Object::cast_to<Camera3D>(cam_obj);
	if (cam == nullptr) {
		return PackedVector2Array();
	}
	const double margin = 64.0;
	const double move_step = 8.0;
	const double turn_deg = 3.0;
	const double turn_sin = std::sin(deg_to_rad_d(turn_deg));
	const int keep_rings = 2;
	const float char_keep_collar = 20.0f;

	const Vector2 size = get_vp_size_safe(cam, Vector2());
	const Vector2 fc((float)focus_chunk.x * 32.0f + 16.0f, (float)focus_chunk.y * 32.0f + 16.0f);
	const double reach = (double)(loaded_reach + 1) * 32.0 * 1.5;
	const double cam_dist = (double)cam->get_global_position().distance_to(Vector3(fc.x, 0.0f, fc.y));
	const double far_d = std::min((double)cam->get_far(), reach + cam_dist + 64.0);

	std::vector<Vector2> pts;
	if (!tight_cull) {
		pts.reserve(48 + (size_t)shadow_outline.size());
		const double near_d = (double)cam->get_near();
		const double far_margin = std::max(margin, far_d * turn_sin * 1.5 + move_step);
		const Vector2 corners[4] = {
			Vector2(0.0f, 0.0f), Vector2(size.x, 0.0f), Vector2(0.0f, size.y), size
		};
		const double depths[2] = { near_d, far_d };
		for (int ci = 0; ci < 4; ci++) {
			for (int di = 0; di < 2; di++) {
				const Vector3 p = cam->project_position(corners[ci], (float)depths[di]);
				const float m = (float)((di == 0) ? margin : far_margin);
				pts.push_back(Vector2(p.x - m, p.z - m));
				pts.push_back(Vector2(p.x + m, p.z - m));
				pts.push_back(Vector2(p.x - m, p.z + m));
				pts.push_back(Vector2(p.x + m, p.z + m));
			}
		}
		const float keep = (float)((keep_rings + 1) * DH_CHUNK);
		pts.push_back(fc + Vector2(-keep, -keep));
		pts.push_back(fc + Vector2(keep, -keep));
		pts.push_back(fc + Vector2(-keep, keep));
		pts.push_back(fc + Vector2(keep, keep));
	} else {
		pts.reserve(64 + (size_t)shadow_outline.size());
		const Vector2 samples[6] = {
			Vector2(0.0f, 0.0f), Vector2(size.x * 0.5f, 0.0f), Vector2(size.x, 0.0f),
			Vector2(0.0f, size.y), Vector2(size.x * 0.5f, size.y), size
		};
		const double near_d = std::max((double)cam->get_near(), 0.05);
		const double far_lim = std::max(far_d, near_d);
		for (int i = 0; i < 6; i++) {
			const Vector3 ro = cam->project_ray_origin(samples[i]);
			const Vector3 rd = cam->project_ray_normal(samples[i]);
			double t0 = near_d;
			double t1 = far_lim;
			if ((double)rd.y < -1e-4 && (double)ro.y > y_lo) {
				const double t_top = ((double)ro.y <= y_hi) ? near_d : ((y_hi - (double)ro.y) / (double)rd.y);
				const double t_bot = (y_lo - (double)ro.y) / (double)rd.y;
				t0 = clampd(t_top, near_d, far_lim);
				t1 = clampd(t_bot, t0, far_lim);
			}
			const double ts[2] = { t0, t1 };
			for (int k = 0; k < 2; k++) {
				const double t = ts[k];
				const Vector3 p = ro + rd * (float)t;
				double m = clampd(t * turn_sin * 1.8 + 10.0, 12.0, margin);
				if (t > 200.0) {
					m = std::max(m, t * turn_sin * 1.5 + move_step);
				}
				const float mf = (float)m;
				pts.push_back(Vector2(p.x - mf, p.z - mf));
				pts.push_back(Vector2(p.x + mf, p.z - mf));
				pts.push_back(Vector2(p.x - mf, p.z + mf));
				pts.push_back(Vector2(p.x + mf, p.z + mf));
			}
		}
		const Vector2 fp = has_fpos ? focus_pos : fc;
		pts.push_back(fp + Vector2(-char_keep_collar, -char_keep_collar));
		pts.push_back(fp + Vector2(char_keep_collar, -char_keep_collar));
		pts.push_back(fp + Vector2(-char_keep_collar, char_keep_collar));
		pts.push_back(fp + Vector2(char_keep_collar, char_keep_collar));
	}

	const int sh_n = shadow_outline.size();
	const int base_n = (int)pts.size();
	PackedVector2Array packed;
	packed.resize(base_n + sh_n);
	Vector2 *pw = packed.ptrw();
	if (base_n > 0) {
		std::memcpy(pw, pts.data(), sizeof(Vector2) * (size_t)base_n);
	}
	if (sh_n > 0) {
		std::memcpy(pw + base_n, shadow_outline.ptr(), sizeof(Vector2) * (size_t)sh_n);
	}
	Geometry2D *g2d = Geometry2D::get_singleton();
	if (g2d == nullptr) {
		return packed;
	}
	return g2d->convex_hull(packed);
}

Vector2i DistantHorizonNative::cull_run_for_row(const PackedVector2Array &hull, int y,
		const Rect2i &square, bool dh_handoff, const Callable &ready_cb) const {
	return cull_run_for_row_impl(hull, y, square, dh_handoff, ready_cb);
}

Array DistantHorizonNative::cull_scan_rows(const PackedVector2Array &hull, const Dictionary &by_row,
		Dictionary runs, const Rect2i &square, bool full, bool dh_handoff,
		const Callable &ready_cb) const {
	std::vector<int32_t> show_xy;
	std::vector<int32_t> hide_xy;
	Array row_keys = by_row.keys();
	const int n_rows = row_keys.size();

	auto inside = [](int x, const Vector2i &r) -> bool {
		return x >= r.x && x <= r.y;
	};

	for (int ri = 0; ri < n_rows; ri++) {
		const Variant &yk = row_keys[ri];
		const int y = (int)yk;
		const Vector2i run = cull_run_for_row_impl(hull, y, square, dh_handoff, ready_cb);
		const Dictionary row = by_row.get(yk, Dictionary());
		const bool has_was = runs.has(yk);
		if (full || !has_was) {
			Array xs = row.keys();
			for (int xi = 0; xi < xs.size(); xi++) {
				const int x = (int)xs[xi];
				if (inside(x, run)) {
					show_xy.push_back(x);
					show_xy.push_back(y);
				} else {
					hide_xy.push_back(x);
					hide_xy.push_back(y);
				}
			}
		} else {
			const Vector2i was = runs.get(yk, Vector2i(1, 0));
			if (was != run) {
				int lo = std::min(was.x, run.x);
				int hi = std::max(was.y, run.y);
				if (was.x > was.y) {
					lo = run.x;
					hi = run.y;
				} else if (run.x > run.y) {
					lo = was.x;
					hi = was.y;
				}
				if (hi - lo + 1 > row.size() * 2) {
					Array xs = row.keys();
					for (int xi = 0; xi < xs.size(); xi++) {
						const int x = (int)xs[xi];
						const bool in_was = inside(x, was);
						const bool in_now = inside(x, run);
						if (in_was != in_now) {
							if (in_now) {
								show_xy.push_back(x);
								show_xy.push_back(y);
							} else {
								hide_xy.push_back(x);
								hide_xy.push_back(y);
							}
						}
					}
				} else {
					for (int x = lo; x <= hi; x++) {
						const bool in_was = inside(x, was);
						const bool in_now = inside(x, run);
						if (in_was != in_now && row.has(x)) {
							if (in_now) {
								show_xy.push_back(x);
								show_xy.push_back(y);
							} else {
								hide_xy.push_back(x);
								hide_xy.push_back(y);
							}
						}
					}
				}
			}
		}
		runs[yk] = run;
	}

	PackedInt32Array out_show;
	PackedInt32Array out_hide;
	if (!show_xy.empty()) {
		out_show.resize((int)show_xy.size());
		std::memcpy(out_show.ptrw(), show_xy.data(), sizeof(int32_t) * show_xy.size());
	}
	if (!hide_xy.empty()) {
		out_hide.resize((int)hide_xy.size());
		std::memcpy(out_hide.ptrw(), hide_xy.data(), sizeof(int32_t) * hide_xy.size());
	}
	Array ret;
	ret.resize(2);
	ret[0] = out_show;
	ret[1] = out_hide;
	return ret;
}

Array DistantHorizonNative::sort_chunks_by_dist(const Array &chunks, const Vector2i &cam_chunk,
		bool descending) const {
	const int n = chunks.size();
	if (n <= 1) {
		return chunks.duplicate();
	}
	struct Item {
		int64_t d2;
		int idx;
		Vector2i c;
	};
	std::vector<Item> items((size_t)n);
	for (int i = 0; i < n; i++) {
		const Vector2i c = chunks[i];
		const int64_t dx = (int64_t)c.x - (int64_t)cam_chunk.x;
		const int64_t dy = (int64_t)c.y - (int64_t)cam_chunk.y;
		items[(size_t)i] = { dx * dx + dy * dy, i, c };
	}
	if (descending) {
		std::sort(items.begin(), items.end(), [](const Item &a, const Item &b) {
			if (a.d2 != b.d2) {
				return a.d2 > b.d2;
			}
			return a.idx > b.idx;
		});
	} else {
		std::sort(items.begin(), items.end(), [](const Item &a, const Item &b) {
			if (a.d2 != b.d2) {
				return a.d2 < b.d2;
			}
			return a.idx < b.idx;
		});
	}
	Array out;
	out.resize(n);
	for (int i = 0; i < n; i++) {
		out[i] = items[(size_t)i].c;
	}
	return out;
}

// --- distant_horizon.gd ---

Array DistantHorizonNative::ring_sections(const Vector2i &center_chunk, int radius_chunks,
		int inner_chunks, const String &quality_name, const String &dropoff_name) const {
	std::vector<RingSpec> specs;
	compute_ring_specs(center_chunk, radius_chunks, inner_chunks, quality_name, dropoff_name, specs);
	Array out;
	out.resize((int)specs.size());
	for (size_t i = 0; i < specs.size(); i++) {
		const RingSpec &s = specs[i];
		Dictionary d;
		d["key"] = s.key;
		d["level"] = s.level;
		d["sx"] = s.sx;
		d["sy"] = s.sy;
		d["sec_chunks"] = s.sec_chunks;
		d["cell_tiles"] = s.cell_tiles;
		d["grid_n"] = s.grid_n;
		d["detail_tier"] = s.detail_tier;
		d["chunk_rect"] = s.chunk_rect;
		out[(int)i] = d;
	}
	return out;
}

Array DistantHorizonNative::sync_sections_diff(const Vector2i &center_chunk, int radius_chunks,
		int eff_inner, const String &quality_name, const String &dropoff_name,
		bool detail_lod_enabled, const Dictionary &sections, const Dictionary &populated_sections) const {
	static const StringName sn_cell_tiles("cell_tiles");
	static const StringName sn_detail_tier("detail_tier");

	std::vector<RingSpec> specs;
	compute_ring_specs(center_chunk, radius_chunks, eff_inner, quality_name, dropoff_name, specs);

	std::unordered_set<Vector3i, Vec3iHash> keep;
	keep.reserve(specs.size() * 2 + 16);

	Array to_add;
	Array to_upd;
	for (size_t i = 0; i < specs.size(); i++) {
		const RingSpec &s = specs[i];
		keep.insert(s.key);
		const int new_dt = detail_lod_enabled ? s.detail_tier : DETAIL_FULL;
		if (sections.has(s.key)) {
			Object *st = sections.get(s.key, Variant());
			if (st != nullptr) {
				const double cur_ct = (double)st->get(sn_cell_tiles);
				const int cur_dt = (int)st->get(sn_detail_tier);
				if (std::abs(cur_ct - s.cell_tiles) > 1e-6 || cur_dt != new_dt) {
					Array u;
					u.resize(4);
					u[0] = st;
					u[1] = s.cell_tiles;
					u[2] = s.grid_n;
					u[3] = new_dt;
					to_upd.append(u);
				}
			}
		} else {
			Array a;
			a.resize(9);
			a[0] = s.key;
			a[1] = s.level;
			a[2] = s.sx;
			a[3] = s.sy;
			a[4] = s.sec_chunks;
			a[5] = s.cell_tiles;
			a[6] = s.grid_n;
			a[7] = new_dt;
			a[8] = populated_sections.has(s.key);
			to_add.append(a);
		}
	}

	Array to_rem;
	Array sec_keys = sections.keys();
	for (int i = 0; i < sec_keys.size(); i++) {
		const Vector3i k = sec_keys[i];
		if (keep.find(k) == keep.end()) {
			Array r;
			r.resize(2);
			r[0] = k;
			r[1] = sections.get(k, Variant());
			to_rem.append(r);
		}
	}

	Array ret;
	ret.resize(3);
	ret[0] = to_add;
	ret[1] = to_upd;
	ret[2] = to_rem;
	return ret;
}

void DistantHorizonNative::lod0_visibility_scan(const Dictionary &sections,
		const Dictionary &loaded_chunks, const Dictionary &mask_levels,
		const Array &vis_keys, bool vis_incremental, bool vis_full) const {
	static const StringName sn_node("node");
	static const StringName sn_level("level");
	static const StringName sn_sx("sx");
	static const StringName sn_sy("sy");
	static const StringName sn_sec_chunks("sec_chunks");

	auto update_l0_node = [&](Object *st, Node3D *node) {
		const int sec = (int)st->get(sn_sec_chunks);
		const int cx0 = (int)st->get(sn_sx) * sec;
		const int cy0 = (int)st->get(sn_sy) * sec;
		bool all_loaded = true;
		for (int dy = 0; dy < sec && all_loaded; dy++) {
			for (int dx = 0; dx < sec; dx++) {
				const Vector2i cc(cx0 + dx, cy0 + dy);
				if (!loaded_chunks.has(cc)) {
					all_loaded = false;
					break;
				}
				if (mask_levels.has(cc) && (double)mask_levels.get(cc, 1.0) < 0.999) {
					all_loaded = false;
					break;
				}
			}
		}
		node->set_visible(!all_loaded);
	};

	if (vis_incremental && !vis_full && !vis_keys.is_empty()) {
		const int vk_n = vis_keys.size();
		for (int i = 0; i < vk_n; i++) {
			Variant stv = sections.get(vis_keys[i], Variant());
			if (stv.get_type() != Variant::OBJECT) {
				continue;
			}
			Object *st = stv;
			if (st == nullptr) {
				continue;
			}
			Variant nv = st->get(sn_node);
			if (nv.get_type() != Variant::OBJECT) {
				continue;
			}
			Node3D *node = Object::cast_to<Node3D>(nv);
			if (node != nullptr) {
				update_l0_node(st, node);
			}
		}
		return;
	}

	Array vals = sections.values();
	const int n = vals.size();
	if (loaded_chunks.is_empty()) {
		for (int i = 0; i < n; i++) {
			Object *st = vals[i];
			if (st == nullptr) {
				continue;
			}
			Variant nv = st->get(sn_node);
			if (nv.get_type() != Variant::OBJECT) {
				continue;
			}
			Node3D *node = Object::cast_to<Node3D>(nv);
			if (node != nullptr && !node->is_visible()) {
				node->set_visible(true);
			}
		}
		return;
	}

	for (int i = 0; i < n; i++) {
		Object *st = vals[i];
		if (st == nullptr) {
			continue;
		}
		Variant nv = st->get(sn_node);
		if (nv.get_type() != Variant::OBJECT) {
			continue;
		}
		Node3D *node = Object::cast_to<Node3D>(nv);
		if (node == nullptr) {
			continue;
		}
		if ((int)st->get(sn_level) != 0) {
			if (!node->is_visible()) {
				node->set_visible(true);
			}
			continue;
		}
		update_l0_node(st, node);
	}
}

PackedByteArray DistantHorizonNative::fill_mask_bytes(const Vector2i &mask_origin, int mask_size,
		const Dictionary &loaded_chunks, const Dictionary &mask_levels) const {
	PackedByteArray out;
	if (mask_size <= 0) {
		return out;
	}
	out.resize(mask_size * mask_size);
	uint8_t *dst = out.ptrw();
	std::memset(dst, 0, (size_t)(mask_size * mask_size));

	Array keys = loaded_chunks.keys();
	const int n = keys.size();
	for (int i = 0; i < n; i++) {
		const Vector2i c = keys[i];
		const int lx = c.x - mask_origin.x;
		const int ly = c.y - mask_origin.y;
		if (lx >= 0 && ly >= 0 && lx < mask_size && ly < mask_size) {
			double lvl = 1.0;
			if (mask_levels.has(c)) {
				lvl = (double)mask_levels.get(c, 1.0);
			}
			lvl = clampd(lvl, 0.0, 1.0);
			dst[ly * mask_size + lx] = (uint8_t)clampi((int)std::llround(lvl * 255.0), 0, 255);
		}
	}
	return out;
}

Array DistantHorizonNative::schedule_scan(const Dictionary &sections, const Vector3 &cam_pos,
		const Array &frustum, const Dictionary &handoff_urgent) const {
	static const StringName sn_dirty("dirty");
	static const StringName sn_has_data("has_data");
	static const StringName sn_building("building");
	static const StringName sn_sec_chunks("sec_chunks");
	static const StringName sn_sx("sx");
	static const StringName sn_sy("sy");
	static const StringName sn_level("level");
	static const StringName sn_key("key");
	static const StringName sn_dist_sq("dist_sq");
	static const StringName sn_in_frustum("in_frustum");

	std::vector<Plane> planes;
	planes.reserve((size_t)frustum.size());
	for (int i = 0; i < frustum.size(); i++) {
		if (frustum[i].get_type() == Variant::PLANE) {
			planes.push_back((Plane)frustum[i]);
		}
	}

	std::unordered_set<Vector3i, Vec3iHash> urgent_secs;
	if (!handoff_urgent.is_empty()) {
		Array ukeys = handoff_urgent.keys();
		urgent_secs.reserve((size_t)ukeys.size() * 5 + 8);
		for (int i = 0; i < ukeys.size(); i++) {
			const Vector2i uc = ukeys[i];
			for (int l = 0; l < 5; l++) {
				const int usec = SECTION_CHUNKS[l];
				urgent_secs.insert(Vector3i(l, floor_div(uc.x, usec), floor_div(uc.y, usec)));
			}
		}
	}

	struct Cand {
		bool urgent;
		bool in_view;
		int level;
		double dsq;
		int orig_idx;
		Object *st;
	};
	std::vector<Cand> cands;
	Array vals = sections.values();
	cands.reserve((size_t)vals.size());
	bool any_building_dirty = false;

	for (int i = 0; i < vals.size(); i++) {
		Object *st = vals[i];
		if (st == nullptr) {
			continue;
		}
		if (!(bool)st->get(sn_dirty) || !(bool)st->get(sn_has_data)) {
			continue;
		}
		if ((bool)st->get(sn_building)) {
			any_building_dirty = true;
			continue;
		}
		const int sec = (int)st->get(sn_sec_chunks);
		const int sx = (int)st->get(sn_sx);
		const int sy = (int)st->get(sn_sy);
		const float span = (float)(sec * DH_CHUNK);
		const Vector3 center3(((float)sx + 0.5f) * span, 0.0f, ((float)sy + 0.5f) * span);
		const double dsq = (double)cam_pos.distance_squared_to(center3);
		bool in_view = true;
		if (!planes.empty()) {
			const float bound = span * 0.75f + 16.0f;
			for (size_t pi = 0; pi < planes.size(); pi++) {
				if (planes[pi].distance_to(center3) > bound) {
					in_view = false;
					break;
				}
			}
		}
		st->set(sn_dist_sq, dsq);
		st->set(sn_in_frustum, in_view);
		const Vector3i key = st->get(sn_key);
		const bool urg = (!urgent_secs.empty()) && (urgent_secs.find(key) != urgent_secs.end());
		cands.push_back({ urg, in_view, (int)st->get(sn_level), dsq, i, st });
	}

	std::sort(cands.begin(), cands.end(), [](const Cand &a, const Cand &b) {
		if (a.urgent != b.urgent) {
			return a.urgent;
		}
		if (a.in_view != b.in_view) {
			return a.in_view;
		}
		if (a.level != b.level) {
			return a.level < b.level;
		}
		if (a.dsq != b.dsq) {
			return a.dsq < b.dsq;
		}
		return a.orig_idx < b.orig_idx;
	});

	Array out_cands;
	out_cands.resize((int)cands.size());
	for (size_t i = 0; i < cands.size(); i++) {
		out_cands[(int)i] = cands[i].st;
	}
	Array ret;
	ret.resize(2);
	ret[0] = out_cands;
	ret[1] = any_building_dirty;
	return ret;
}

Array DistantHorizonNative::gather_section_src(Dictionary mem_chunks, Object *cache,
		int cx0, int cy0, int side, int margin) const {
	static const StringName sn_tiles("tiles");
	static const StringName sn_protos("protos");
	static const StringName sn_flags("flags");
	static const StringName sn_get_chunk("get_chunk");

	const bool has_cache = (cache != nullptr && cache->has_method(sn_get_chunk));
	margin = std::max(margin, 0);
	const int inner = side;
	side += margin * 2;
	Array src;
	src.resize(side * side);
	bool any = false;
	for (int oy = 0; oy < side; oy++) {
		for (int ox = 0; ox < side; ox++) {
			const Vector2i c(cx0 + ox - margin, cy0 + oy - margin);
			Variant chv = mem_chunks.get(c, Variant());
			if (chv.get_type() == Variant::NIL && has_cache) {
				chv = cache->call(sn_get_chunk, c.x, c.y);
				if (chv.get_type() != Variant::NIL) {
					mem_chunks[c] = chv;
				}
			}
			if (chv.get_type() != Variant::OBJECT) {
				continue;
			}
			Object *ch = chv;
			if (ch == nullptr) {
				continue;
			}
			Array slot;
			slot.resize(3);
			slot[0] = ch->get(sn_tiles);
			slot[1] = ch->get(sn_protos);
			slot[2] = ch->get(sn_flags);
			src[oy * side + ox] = slot;
			any = any || (ox >= margin && oy >= margin && ox < margin + inner && oy < margin + inner);
		}
	}
	Array ret;
	ret.resize(3);
	ret[0] = src;
	ret[1] = side;
	ret[2] = any;
	return ret;
}

bool DistantHorizonNative::section_uses(const PackedInt32Array &tiles, const PackedInt32Array &protos,
		const PackedInt32Array &tile_ids, const PackedInt32Array &ent_ids) const {
	const int tn = tiles.size();
	const int32_t *tp = tiles.ptr();
	const int tid_n = tile_ids.size();
	const int32_t *tid_p = tile_ids.ptr();
	if (tn > 0 && tid_n > 0) {
		for (int i = 0; i < tid_n; i++) {
			const int32_t target = tid_p[i];
			for (int j = 0; j < tn; j++) {
				if (tp[j] == target) {
					return true;
				}
			}
		}
	}
	const int pn = protos.size();
	const int32_t *pp = protos.ptr();
	const int eid_n = ent_ids.size();
	const int32_t *eid_p = ent_ids.ptr();
	if (pn > 0 && eid_n > 0) {
		for (int i = 0; i < eid_n; i++) {
			const int32_t target = eid_p[i];
			for (int j = 0; j < pn; j++) {
				if (pp[j] == target) {
					return true;
				}
			}
		}
	}
	return false;
}

bool DistantHorizonNative::runs_have(const PackedInt32Array &runs, int x) const {
	return runs_have_impl(runs, x);
}

bool DistantHorizonNative::runs_meet(const PackedInt32Array &runs, int a, int b) const {
	return runs_meet_impl(runs, a, b);
}

PackedInt32Array DistantHorizonNative::runs_subtract(int x0, int x1, const PackedInt32Array &runs) const {
	std::vector<int32_t> out_v;
	int at = x0;
	const int n = runs.size();
	const int32_t *p = runs.ptr();
	for (int i = 0; i + 1 < n; i += 2) {
		const int a = p[i];
		const int b = p[i + 1];
		if (b <= at) {
			continue;
		}
		if (a >= x1) {
			break;
		}
		if (a > at) {
			out_v.push_back(at);
			out_v.push_back(a);
		}
		at = std::max(at, b);
		if (at >= x1) {
			break;
		}
	}
	if (at < x1) {
		out_v.push_back(at);
		out_v.push_back(x1);
	}
	PackedInt32Array out;
	if (!out_v.empty()) {
		out.resize((int)out_v.size());
		std::memcpy(out.ptrw(), out_v.data(), sizeof(int32_t) * out_v.size());
	}
	return out;
}

PackedInt32Array DistantHorizonNative::normalized_runs(const PackedInt32Array &runs) const {
	const int n = runs.size();
	const int32_t *p = runs.ptr();
	bool sorted = true;
	for (int i = 2; i + 1 < n; i += 2) {
		if (p[i] < p[i - 1]) {
			sorted = false;
			break;
		}
	}
	if (sorted) {
		bool touching = false;
		for (int i = 2; i + 1 < n; i += 2) {
			if (p[i] == p[i - 1]) {
				touching = true;
				break;
			}
		}
		if (!touching) {
			return runs;
		}
	}
	std::vector<std::pair<int32_t, int32_t>> pairs;
	pairs.reserve((size_t)(n / 2));
	for (int i = 0; i + 1 < n; i += 2) {
		pairs.push_back({ p[i], p[i + 1] });
	}
	std::sort(pairs.begin(), pairs.end());
	std::vector<int32_t> merged;
	merged.reserve(pairs.size() * 2);
	for (size_t i = 0; i < pairs.size(); i++) {
		if (!merged.empty() && pairs[i].first <= merged.back()) {
			merged.back() = std::max(merged.back(), pairs[i].second);
		} else {
			merged.push_back(pairs[i].first);
			merged.push_back(pairs[i].second);
		}
	}
	PackedInt32Array out;
	if (!merged.empty()) {
		out.resize((int)merged.size());
		std::memcpy(out.ptrw(), merged.data(), sizeof(int32_t) * merged.size());
	}
	return out;
}

Array DistantHorizonNative::diff_map_runs(const Dictionary &pending_rows, const Dictionary &old_rows,
		bool was_known, const Dictionary &sections) const {
	Dictionary norm_rows;
	Array pkeys = pending_rows.keys();
	const int pkn = pkeys.size();
	for (int i = 0; i < pkn; i++) {
		const Variant &cy_v = pkeys[i];
		Variant rv = pending_rows[cy_v];
		PackedInt32Array runs = (rv.get_type() == Variant::PACKED_INT32_ARRAY) ? (PackedInt32Array)rv : PackedInt32Array();
		norm_rows[cy_v] = normalized_runs(runs);
	}

	Array affected;
	if (was_known) {
		std::unordered_set<Vector3i, Vec3iHash> seen;
		std::vector<int32_t> fresh;
		for (int i = 0; i < pkn; i++) {
			const Variant &cy_v = pkeys[i];
			const int cy = (int)(int64_t)cy_v;
			const PackedInt32Array new_runs = norm_rows[cy_v];
			const int nn = new_runs.size();
			if (nn < 2) {
				continue;
			}
			Variant ov = old_rows.get(cy, Variant());
			if (ov.get_type() != Variant::PACKED_INT32_ARRAY && cy_v.get_type() != Variant::INT) {
				ov = old_rows.get(cy_v, Variant());
			}
			const PackedInt32Array old_runs = (ov.get_type() == Variant::PACKED_INT32_ARRAY)
					? (PackedInt32Array)ov
					: PackedInt32Array();
			const int on = old_runs.size();
			const int32_t *np = new_runs.ptr();
			const int32_t *op = old_runs.ptr();
			if (nn == on && std::memcmp(np, op, sizeof(int32_t) * (size_t)nn) == 0) {
				continue;
			}
			for (int ri = 0; ri + 1 < nn; ri += 2) {
				const int x0 = np[ri];
				const int x1 = np[ri + 1];
				if (x1 <= x0) {
					continue;
				}
				fresh.clear();
				int at = x0;
				for (int oi = 0; oi + 1 < on; oi += 2) {
					const int a = op[oi];
					const int b = op[oi + 1];
					if (b <= at) {
						continue;
					}
					if (a >= x1) {
						break;
					}
					if (a > at) {
						fresh.push_back(at);
						fresh.push_back(a);
					}
					at = std::max(at, b);
					if (at >= x1) {
						break;
					}
				}
				if (at < x1) {
					fresh.push_back(at);
					fresh.push_back(x1);
				}
				for (size_t fi = 0; fi + 1 < fresh.size(); fi += 2) {
					const int fx0 = fresh[fi];
					const int fx1 = fresh[fi + 1];
					if (fx1 <= fx0) {
						continue;
					}
					for (int l = 0; l < 5; l++) {
						const int sec = SECTION_CHUNKS[l];
						const int sy = floor_div(cy, sec);
						const int sx0 = floor_div(fx0, sec);
						const int sx1 = floor_div(fx1 - 1, sec);
						for (int sx = sx0; sx <= sx1; sx++) {
							const Vector3i key(l, sx, sy);
							if (seen.insert(key).second && sections.has(key)) {
								affected.append(key);
							}
						}
					}
				}
			}
		}
	} else {
		affected = sections.keys();
	}

	Array ret;
	ret.resize(2);
	ret[0] = norm_rows;
	ret[1] = affected;
	return ret;
}

bool DistantHorizonNative::retiree_ready_scan(const Rect2i &rect, const Dictionary &sections) const {
	static const StringName sn_sx("sx");
	static const StringName sn_sy("sy");
	static const StringName sn_sec_chunks("sec_chunks");
	Array vals = sections.values();
	for (int i = 0; i < vals.size(); i++) {
		Object *st = vals[i];
		if (st == nullptr) {
			continue;
		}
		const int sec = (int)st->get(sn_sec_chunks);
		const Rect2i srect((int)st->get(sn_sx) * sec, (int)st->get(sn_sy) * sec, sec, sec);
		if (!srect.intersects(rect)) {
			continue;
		}
		if (section_blocks_obj(st)) {
			return false;
		}
	}
	return true;
}

bool DistantHorizonNative::retiree_ready_indexed(Dictionary entry, const Dictionary &sections) const {
	static const StringName sn_key("key");
	Variant blk = entry.get("blk", Variant());
	if (blk.get_type() != Variant::NIL) {
		Variant bstv = sections.get(blk, Variant());
		if (bstv.get_type() == Variant::OBJECT) {
			Object *bst = bstv;
			if (bst != nullptr && section_blocks_obj(bst)) {
				return false;
			}
		}
	}
	const Rect2i rect = entry.get("rect", Rect2i());
	const int rx0 = rect.position.x;
	const int ry0 = rect.position.y;
	const int rx1 = rx0 + rect.size.x - 1;
	const int ry1 = ry0 + rect.size.y - 1;
	for (int l = 0; l < 5; l++) {
		const int sec = SECTION_CHUNKS[l];
		const int sx0 = floor_div(rx0, sec);
		const int sx1 = floor_div(rx1, sec);
		const int sy0 = floor_div(ry0, sec);
		const int sy1 = floor_div(ry1, sec);
		for (int sy = sy0; sy <= sy1; sy++) {
			for (int sx = sx0; sx <= sx1; sx++) {
				Variant stv = sections.get(Vector3i(l, sx, sy), Variant());
				if (stv.get_type() == Variant::OBJECT) {
					Object *st = stv;
					if (st != nullptr && section_blocks_obj(st)) {
						entry["blk"] = st->get(sn_key);
						return false;
					}
				}
			}
		}
	}
	entry.erase("blk");
	return true;
}

Array DistantHorizonNative::drive_lod_sub_prepare(const Dictionary &sections, const Vector3 &cam_pos,
		const Array &frustum, int64_t now_ms, bool charted_known, bool map_old,
		const Dictionary &charted_sections, const Dictionary &charted_rows,
		Dictionary charted_sec_cache) const {
	static const StringName sn_key("key");
	static const StringName sn_complete("complete");
	static const StringName sn_next_sub_msec("next_sub_msec");
	static const StringName sn_needs_missing_scan("needs_missing_scan");
	static const StringName sn_sec_chunks("sec_chunks");
	static const StringName sn_sx("sx");
	static const StringName sn_sy("sy");
	static const StringName sn_level("level");
	static const StringName sn_node("node");
	static const StringName sn_cell_tiles("cell_tiles");

	std::vector<Plane> planes;
	planes.reserve((size_t)frustum.size());
	for (int i = 0; i < frustum.size(); i++) {
		if (frustum[i].get_type() == Variant::PLANE) {
			planes.push_back((Plane)frustum[i]);
		}
	}

	auto is_sec_charted = [&](const Vector3i &k) -> bool {
		if (map_old) {
			return charted_sections.has(k);
		}
		if (charted_sec_cache.has(k)) {
			return (bool)charted_sec_cache.get(k, false);
		}
		const int sec = SECTION_CHUNKS[k.x];
		const int x0 = k.y * sec;
		const int y0 = k.z * sec;
		bool found = false;
		for (int cy = y0; cy < y0 + sec; cy++) {
			Variant rv = charted_rows.get(cy, Variant());
			if (rv.get_type() == Variant::PACKED_INT32_ARRAY) {
				if (runs_meet_impl((PackedInt32Array)rv, x0, x0 + sec)) {
					found = true;
					break;
				}
			}
		}
		charted_sec_cache[k] = found;
		return found;
	};

	struct RowItem {
		bool in_view;
		bool has_node;
		int level;
		int target_res;
		double dsq;
		int orig_idx;
		Object *st;
	};

	std::vector<RowItem> all_rows;
	std::vector<RowItem> outer_rows;
	std::vector<RowItem> near_rows;
	Array vals = sections.values();
	all_rows.reserve((size_t)vals.size());

	for (int i = 0; i < vals.size(); i++) {
		Object *st = vals[i];
		if (st == nullptr) {
			continue;
		}
		if ((bool)st->get(sn_complete) || (int64_t)st->get(sn_next_sub_msec) > now_ms) {
			continue;
		}
		const Vector3i k = st->get(sn_key);
		if (charted_known && !is_sec_charted(k)) {
			st->set(sn_complete, true);
			st->set(sn_needs_missing_scan, false);
			continue;
		}
		const int sec = (int)st->get(sn_sec_chunks);
		const int sx = (int)st->get(sn_sx);
		const int sy = (int)st->get(sn_sy);
		const float span = (float)(sec * DH_CHUNK);
		const Vector3 center3(((float)sx + 0.5f) * span, 0.0f, ((float)sy + 0.5f) * span);
		bool in_view = true;
		if (!planes.empty()) {
			const float bound = span * 0.75f + 16.0f;
			for (size_t pi = 0; pi < planes.size(); pi++) {
				if (planes[pi].distance_to(center3) > bound) {
					in_view = false;
					break;
				}
			}
		}
		Variant nv = st->get(sn_node);
		const bool has_node = (nv.get_type() == Variant::OBJECT && nv.get_validated_object() != nullptr);
		const int level = (int)st->get(sn_level);
		const int target_res = snap_res_impl((double)st->get(sn_cell_tiles));
		const double dsq = (double)cam_pos.distance_squared_to(center3);
		const RowItem item{ in_view, has_node, level, target_res, dsq, i, st };
		all_rows.push_back(item);
		if ((bool)st->get(sn_needs_missing_scan)) {
			if (target_res >= 32) {
				outer_rows.push_back(item);
			} else {
				near_rows.push_back(item);
			}
		}
	}

	auto cmp_pass1 = [](const RowItem &a, const RowItem &b) {
		if (a.in_view != b.in_view) {
			return a.in_view;
		}
		if (a.has_node != b.has_node) {
			return !a.has_node;
		}
		if (a.dsq != b.dsq) {
			return a.dsq < b.dsq;
		}
		return a.orig_idx < b.orig_idx;
	};
	auto cmp_pass2 = [](const RowItem &a, const RowItem &b) {
		if (a.in_view != b.in_view) {
			return a.in_view;
		}
		if (a.level != b.level) {
			return a.level < b.level;
		}
		if (a.dsq != b.dsq) {
			return a.dsq < b.dsq;
		}
		return a.orig_idx < b.orig_idx;
	};

	std::sort(outer_rows.begin(), outer_rows.end(), cmp_pass1);
	std::sort(near_rows.begin(), near_rows.end(), cmp_pass1);
	std::sort(all_rows.begin(), all_rows.end(), cmp_pass2);

	auto to_gd_rows = [](const std::vector<RowItem> &src) -> Array {
		Array out;
		out.resize((int)src.size());
		for (size_t i = 0; i < src.size(); i++) {
			const RowItem &r = src[i];
			Array row;
			row.resize(6);
			row[0] = r.in_view;
			row[1] = r.has_node;
			row[2] = r.level;
			row[3] = r.target_res;
			row[4] = r.dsq;
			row[5] = r.st;
			out[(int)i] = row;
		}
		return out;
	};

	Array ret;
	ret.resize(3);
	ret[0] = to_gd_rows(outer_rows);
	ret[1] = to_gd_rows(near_rows);
	ret[2] = to_gd_rows(all_rows);
	return ret;
}

Array DistantHorizonNative::collect_want_batch(const Array &bucket, bool missing_only, int fixed_res,
		int64_t now_ms, bool sub_scan_old, int64_t budget_usec, Dictionary scan_resume,
		bool map_old, bool charted_known, const Dictionary &charted,
		const Dictionary &charted_rows, const Dictionary &charted_extra,
		const Dictionary &missing_chunks, const Dictionary &stale_chunks,
		Dictionary requested_chunks, Dictionary in_flight,
		Dictionary mem_chunks, Object *cache, bool cache_on, bool cache_get,
		const Dictionary &cached_region_revs) const {
	return collect_want_batch_impl(bucket, missing_only, fixed_res, now_ms, sub_scan_old, budget_usec,
			scan_resume, map_old, charted_known, charted, charted_rows, charted_extra,
			missing_chunks, stale_chunks, requested_chunks, in_flight, mem_chunks,
			cache, cache_on, cache_get, cached_region_revs, nullptr);
}

Array DistantHorizonNative::collect_want_batch_narrow(const Array &bucket, bool missing_only, int fixed_res,
		int64_t now_ms, bool sub_scan_old, int64_t budget_usec, Dictionary scan_resume,
		bool map_old, bool charted_known, const Dictionary &charted,
		const Dictionary &charted_rows, const Dictionary &charted_extra,
		const Dictionary &missing_chunks, const Dictionary &stale_chunks,
		Dictionary requested_chunks, Dictionary in_flight,
		Dictionary mem_chunks, Object *cache, bool cache_on, bool cache_get,
		const Dictionary &cached_region_revs, const Dictionary &loaded_chunks) const {
	return collect_want_batch_impl(bucket, missing_only, fixed_res, now_ms, sub_scan_old, budget_usec,
			scan_resume, map_old, charted_known, charted, charted_rows, charted_extra,
			missing_chunks, stale_chunks, requested_chunks, in_flight, mem_chunks,
			cache, cache_on, cache_get, cached_region_revs, &loaded_chunks);
}

Array DistantHorizonNative::collect_want_batch_impl(const Array &bucket, bool missing_only, int fixed_res,
		int64_t now_ms, bool sub_scan_old, int64_t budget_usec, Dictionary scan_resume,
		bool map_old, bool charted_known, const Dictionary &charted,
		const Dictionary &charted_rows, const Dictionary &charted_extra,
		const Dictionary &missing_chunks, const Dictionary &stale_chunks,
		Dictionary requested_chunks, Dictionary in_flight,
		Dictionary mem_chunks, Object *cache, bool cache_on, bool cache_get,
		const Dictionary &cached_region_revs, const Dictionary *loaded_chunks) const {
	static const StringName sn_key("key");
	static const StringName sn_needs_missing_scan("needs_missing_scan");
	static const StringName sn_sx("sx");
	static const StringName sn_sy("sy");
	static const StringName sn_sec_chunks("sec_chunks");
	static const StringName sn_cell_tiles("cell_tiles");
	static const StringName sn_scan_row("scan_row");
	static const StringName sn_scan_mode("scan_mode");
	static const StringName sn_scan_flags("scan_flags");
	static const StringName sn_scan_cooldown("scan_cooldown");
	static const StringName sn_scan_added("scan_added");
	static const StringName sn_complete("complete");
	static const StringName sn_next_sub_msec("next_sub_msec");
	static const StringName sn_res("res");
	static const StringName sn_is_region_loaded("is_region_loaded");
	static const StringName sn_request_region("request_region");
	static const StringName sn_get_chunk("get_chunk");

	Time *time_sing = Time::get_singleton();
	const uint64_t scan_t0 = time_sing->get_ticks_usec();

	int chosen_res = fixed_res;
	Array batch;
	int batch_limit = (fixed_res >= 16) ? LOD_SUB_BATCH_COARSE : LOD_SUB_BATCH;
	int sections_scanned = 0;
	const int n_bucket = bucket.size();

	if (sub_scan_old) {
		for (int bi = 0; bi < n_bucket; bi++) {
			if (batch.size() >= batch_limit) {
				break;
			}
			if (sections_scanned > 0 && (int64_t)(time_sing->get_ticks_usec() - scan_t0) >= budget_usec) {
				break;
			}
			const Array entry = bucket[bi];
			Object *st = entry[5];
			if (st == nullptr) {
				continue;
			}
			if (missing_only && !(bool)st->get(sn_needs_missing_scan)) {
				continue;
			}
			const int target_res = (int)entry[3];
			const int req_res = (fixed_res > 0) ? fixed_res : target_res;
			if (!missing_only && chosen_res >= 0 && target_res != chosen_res) {
				continue;
			}
			sections_scanned += 1;
			const int sec_chunks = (int)st->get(sn_sec_chunks);
			const int cx0 = (int)st->get(sn_sx) * sec_chunks;
			const int cy0 = (int)st->get(sn_sy) * sec_chunks;
			const int step = std::max(1, (int)std::llround((double)st->get(sn_cell_tiles) / (double)DH_CHUNK));
			bool all_satisfied = true;
			bool any_missing_null = false;
			bool any_pending_cache = false;
			int cooldown_skipped = 0;
			int added_from_st = 0;
			bool hit_batch_cap = false;

			for (int cy_off = 0; cy_off < sec_chunks; cy_off += step) {
				for (int cx_off = 0; cx_off < sec_chunks; cx_off += step) {
					bool block_has_any = false;
					bool block_satisfied = false;
					bool block_pending_cache = false;
					bool block_skipped_loaded = false;
					Vector2i pick(0x7fffffff, 0);
					for (int dy = 0; dy < step; dy++) {
						const int cy = cy0 + cy_off + dy;
						PackedInt32Array row_runs;
						bool has_row_runs = false;
						if (charted_known && !map_old) {
							Variant rv = charted_rows.get(cy, Variant());
							if (rv.get_type() == Variant::PACKED_INT32_ARRAY) {
								row_runs = rv;
								has_row_runs = true;
							}
						}
						for (int dx = 0; dx < step; dx++) {
							const Vector2i c(cx0 + cx_off + dx, cy);
							if (loaded_chunks != nullptr && loaded_chunks->has(c)) {
								block_skipped_loaded = true;
								continue;
							}
							if (missing_chunks.has(c)) {
								continue;
							}
							if (charted_known) {
								if (map_old) {
									if (!charted.has(c)) {
										continue;
									}
								} else if (!charted_extra.has(c) && (!has_row_runs || !runs_have_impl(row_runs, c.x))) {
									continue;
								}
							}
							if (cache_on) {
								const Vector2i r(floor_div(c.x, LOD_CACHE_REGION), floor_div(c.y, LOD_CACHE_REGION));
								if (cached_region_revs.has(r)) {
									if (!(bool)cache->call(sn_is_region_loaded, r.x, r.y)) {
										cache->call(sn_request_region, r.x, r.y);
										if (!(bool)cache->call(sn_is_region_loaded, r.x, r.y)) {
											block_pending_cache = true;
											any_pending_cache = true;
											continue;
										}
									}
								}
							}
							Variant existing = mem_chunks.get(c, Variant());
							if (existing.get_type() == Variant::NIL && cache_get) {
								existing = cache->call(sn_get_chunk, c.x, c.y);
								if (existing.get_type() != Variant::NIL) {
									mem_chunks[c] = existing;
								}
							}
							if (existing.get_type() == Variant::OBJECT && ((Object *)existing) != nullptr) {
								block_has_any = true;
								const bool stale = stale_chunks.has(c);
								if (!stale && (int)((Object *)existing)->get(sn_res) <= target_res) {
									block_satisfied = true;
									break;
								}
								if (pick.x == 0x7fffffff || stale) {
									pick = c;
								}
							} else if (pick.x == 0x7fffffff) {
								pick = c;
							}
						}
						if (block_satisfied) {
							break;
						}
					}
					if (block_satisfied) {
						continue;
					}
					if (block_pending_cache) {
						all_satisfied = false;
						continue;
					}
					if (block_skipped_loaded) {
						all_satisfied = false;
					}
					if (pick.x == 0x7fffffff) {
						continue;
					}
					all_satisfied = false;
					if (!block_has_any) {
						any_missing_null = true;
					}
					if (missing_only && block_has_any) {
						continue;
					}
					if (batch.size() >= batch_limit) {
						hit_batch_cap = true;
						continue;
					}
					const int64_t last_req = (int64_t)requested_chunks.get(pick, (int64_t)-100000);
					if (now_ms - last_req < 10000) {
						cooldown_skipped += 1;
						continue;
					}
					if (chosen_res < 0) {
						chosen_res = req_res;
						batch_limit = (chosen_res >= 16) ? LOD_SUB_BATCH_COARSE : LOD_SUB_BATCH;
					}
					requested_chunks[pick] = now_ms;
					in_flight[pick] = now_ms;
					Array pair;
					pair.resize(2);
					pair[0] = pick.x;
					pair[1] = pick.y;
					batch.append(pair);
					added_from_st += 1;
				}
			}

			if (all_satisfied && !any_pending_cache && charted_known) {
				st->set(sn_complete, true);
				st->set(sn_needs_missing_scan, false);
			} else if (missing_only && !any_pending_cache && !hit_batch_cap && !any_missing_null && charted_known) {
				st->set(sn_needs_missing_scan, false);
			}
			if (!missing_only && added_from_st == 0 && cooldown_skipped > 0 && batch.size() < batch_limit) {
				st->set(sn_next_sub_msec, now_ms + 2000);
			}
		}
		Array ret;
		ret.resize(2);
		ret[0] = chosen_res;
		ret[1] = batch;
		return ret;
	}

	// Row-budgeted scan (--dh-sub-scan=new, default)
	std::unordered_map<Vector2i, bool, Vec2iHash> region_pending;
	const Vector2i call_key(missing_only ? 1 : 0, fixed_res);
	int start = 0;
	if (scan_resume.has(call_key)) {
		const Variant resume_v = scan_resume.get(call_key, Variant());
		scan_resume.erase(call_key);
		for (int i = 0; i < n_bucket; i++) {
			const Array entry = bucket[i];
			Object *st = entry[5];
			if (st != nullptr && st->get(sn_key) == resume_v) {
				start = i;
				break;
			}
		}
	}

	std::vector<PackedInt32Array> row_runs_vec;
	std::vector<bool> row_has_runs;

	for (int bi = 0; bi < n_bucket; bi++) {
		const Array entry = bucket[(start + bi) % n_bucket];
		if (batch.size() >= batch_limit) {
			break;
		}
		if (sections_scanned > 0 && (int64_t)(time_sing->get_ticks_usec() - scan_t0) >= budget_usec) {
			Object *st_r = entry[5];
			if (st_r != nullptr) {
				scan_resume[call_key] = st_r->get(sn_key);
			}
			break;
		}
		Object *st = entry[5];
		if (st == nullptr) {
			continue;
		}
		if (missing_only && !(bool)st->get(sn_needs_missing_scan)) {
			continue;
		}
		const int target_res = (int)entry[3];
		const int req_res = (fixed_res > 0) ? fixed_res : target_res;
		if (!missing_only && chosen_res >= 0 && target_res != chosen_res) {
			continue;
		}

		sections_scanned += 1;
		const int sec_chunks = (int)st->get(sn_sec_chunks);
		const int cx0 = (int)st->get(sn_sx) * sec_chunks;
		const int cy0 = (int)st->get(sn_sy) * sec_chunks;
		const int step = std::max(1, (int)std::llround((double)st->get(sn_cell_tiles) / (double)DH_CHUNK));
		const Vector3i mode(missing_only ? 1 : 0, req_res, target_res);
		int flags = 0;
		int cooldown_skipped = 0;
		int added_from_st = 0;
		int row0 = 0;
		const int cur_scan_row = (int)st->get(sn_scan_row);
		if (cur_scan_row > 0 && (Vector3i)st->get(sn_scan_mode) == mode) {
			row0 = cur_scan_row;
			flags = (int)st->get(sn_scan_flags);
			cooldown_skipped = (int)st->get(sn_scan_cooldown);
			added_from_st = (int)st->get(sn_scan_added);
		}
		st->set(sn_scan_row, 0);
		bool stopped = false;

		int cy_off = row0;
		while (cy_off < sec_chunks) {
			if (cy_off > row0 && (int64_t)(time_sing->get_ticks_usec() - scan_t0) >= budget_usec) {
				st->set(sn_scan_row, cy_off);
				st->set(sn_scan_mode, mode);
				st->set(sn_scan_flags, flags);
				st->set(sn_scan_cooldown, cooldown_skipped);
				st->set(sn_scan_added, added_from_st);
				scan_resume[call_key] = st->get(sn_key);
				stopped = true;
				break;
			}
			if (charted_known && !map_old) {
				row_runs_vec.resize((size_t)step);
				row_has_runs.assign((size_t)step, false);
				for (int dy = 0; dy < step; dy++) {
					Variant rv = charted_rows.get(cy0 + cy_off + dy, Variant());
					if (rv.get_type() == Variant::PACKED_INT32_ARRAY) {
						row_runs_vec[(size_t)dy] = rv;
						row_has_runs[(size_t)dy] = true;
					}
				}
			}
			for (int cx_off = 0; cx_off < sec_chunks; cx_off += step) {
				bool block_has_any = false;
				bool block_satisfied = false;
				bool block_pending_cache = false;
				bool block_skipped_loaded = false;
				Vector2i pick(0x7fffffff, 0);
				for (int dy = 0; dy < step; dy++) {
					const bool has_rr = (charted_known && !map_old && row_has_runs[(size_t)dy]);
					for (int dx = 0; dx < step; dx++) {
						const Vector2i c(cx0 + cx_off + dx, cy0 + cy_off + dy);
						if (loaded_chunks != nullptr && loaded_chunks->has(c)) {
							block_skipped_loaded = true;
							continue;
						}
						if (missing_chunks.has(c)) {
							continue;
						}
						if (charted_known) {
							if (map_old) {
								if (!charted.has(c)) {
									continue;
								}
							} else if (!charted_extra.has(c)
									&& (!has_rr || !runs_have_impl(row_runs_vec[(size_t)dy], c.x))) {
								continue;
							}
						}
						if (cache_on) {
							const Vector2i r(floor_div(c.x, LOD_CACHE_REGION), floor_div(c.y, LOD_CACHE_REGION));
							if (cached_region_revs.has(r)) {
								auto it = region_pending.find(r);
								bool pv = false;
								if (it == region_pending.end()) {
									if (!(bool)cache->call(sn_is_region_loaded, r.x, r.y)) {
										cache->call(sn_request_region, r.x, r.y);
										pv = !(bool)cache->call(sn_is_region_loaded, r.x, r.y);
									}
									region_pending[r] = pv;
								} else {
									pv = it->second;
								}
								if (pv) {
									block_pending_cache = true;
									flags |= SCAN_PENDING_CACHE;
									continue;
								}
							}
						}
						Variant existing = mem_chunks.get(c, Variant());
						if (existing.get_type() == Variant::NIL && cache_get) {
							existing = cache->call(sn_get_chunk, c.x, c.y);
							if (existing.get_type() != Variant::NIL) {
								mem_chunks[c] = existing;
							}
						}
						if (existing.get_type() == Variant::OBJECT && ((Object *)existing) != nullptr) {
							block_has_any = true;
							const bool stale = stale_chunks.has(c);
							if (!stale && (int)((Object *)existing)->get(sn_res) <= target_res) {
								block_satisfied = true;
								break;
							}
							if (pick.x == 0x7fffffff || stale) {
								pick = c;
							}
						} else if (pick.x == 0x7fffffff) {
							pick = c;
						}
					}
					if (block_satisfied) {
						break;
					}
				}
				if (block_satisfied) {
					continue;
				}
				if (block_pending_cache) {
					flags |= SCAN_UNSATISFIED;
					continue;
				}
				if (block_skipped_loaded) {
					flags |= SCAN_UNSATISFIED;
				}
				if (pick.x == 0x7fffffff) {
					continue;
				}
				flags |= SCAN_UNSATISFIED;
				if (!block_has_any) {
					flags |= SCAN_MISSING_NULL;
				}
				if (missing_only && block_has_any) {
					continue;
				}
				if (batch.size() >= batch_limit) {
					flags |= SCAN_BATCH_CAP;
					continue;
				}
				const int64_t last_req = (int64_t)requested_chunks.get(pick, (int64_t)-100000);
				if (now_ms - last_req < 10000) {
					cooldown_skipped += 1;
					continue;
				}
				if (chosen_res < 0) {
					chosen_res = req_res;
					batch_limit = (chosen_res >= 16) ? LOD_SUB_BATCH_COARSE : LOD_SUB_BATCH;
				}
				requested_chunks[pick] = now_ms;
				in_flight[pick] = now_ms;
				Array pair;
				pair.resize(2);
				pair[0] = pick.x;
				pair[1] = pick.y;
				batch.append(pair);
				added_from_st += 1;
			}
			cy_off += step;
		}

		if (stopped) {
			break;
		}
		const bool all_satisfied = (flags & SCAN_UNSATISFIED) == 0;
		const bool any_pending_cache = (flags & SCAN_PENDING_CACHE) != 0;
		if (all_satisfied && !any_pending_cache && charted_known) {
			st->set(sn_complete, true);
			st->set(sn_needs_missing_scan, false);
		} else if (missing_only && !any_pending_cache && (flags & SCAN_BATCH_CAP) == 0
				&& (flags & SCAN_MISSING_NULL) == 0 && charted_known) {
			st->set(sn_needs_missing_scan, false);
		}
		if (!missing_only && added_from_st == 0 && cooldown_skipped > 0 && batch.size() < batch_limit) {
			st->set(sn_next_sub_msec, now_ms + 2000);
		}
	}

	Array ret;
	ret.resize(2);
	ret[0] = chosen_res;
	ret[1] = batch;
	return ret;
}

void DistantHorizonNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("pack_bake_entities", "ent_values"), &DistantHorizonNative::pack_bake_entities);
	ClassDB::bind_method(D_METHOD("pack_bake_entities_dict", "entities"), &DistantHorizonNative::pack_bake_entities_dict);
	ClassDB::bind_method(D_METHOD("bake_chunk_packed", "cx", "cy", "target_res", "tile_ids", "ent_pids", "ent_pos", "ent_dirs", "proto_cat", "proto_prio", "proto_glow", "proto_hint", "proto_box"), &DistantHorizonNative::bake_chunk_packed);
	ClassDB::bind_method(D_METHOD("bake_tiles", "target_res", "around", "kind_of"), &DistantHorizonNative::bake_tiles);
	ClassDB::bind_method(D_METHOD("bake_chunk_dict", "cx", "cy", "target_res", "tile_ids", "entities", "proto_cat", "proto_prio", "proto_glow", "proto_hint", "proto_box"), &DistantHorizonNative::bake_chunk_dict);

	ClassDB::bind_method(D_METHOD("view_choose", "dists", "models", "cap", "slack"), &DistantHorizonNative::view_choose);
	ClassDB::bind_method(D_METHOD("cone_planes", "cam", "vp_size", "far_tiles", "pad_deg", "margin"), &DistantHorizonNative::cone_planes);
	ClassDB::bind_method(D_METHOD("cone_chunks", "cam", "vp_size", "ring_offsets", "cone_r", "max_subs", "collar", "base_yr", "per_chunk", "g_b0", "g_n", "g_range", "fading", "p_on", "p_b0", "p_n", "p_range", "lead"), &DistantHorizonNative::cone_chunks, DEFVAL(Vector2i(0, 0)));
	ClassDB::bind_method(D_METHOD("ground_slab_points", "cam", "max_far", "y_lo", "y_hi"), &DistantHorizonNative::ground_slab_points);
	ClassDB::bind_method(D_METHOD("ground_view_rect", "cam", "max_far", "pad", "y_lo", "y_hi"), &DistantHorizonNative::ground_view_rect);

	ClassDB::bind_method(D_METHOD("cull_outline", "cam", "focus_chunk", "loaded_reach", "tight_cull", "y_lo", "y_hi", "focus_pos", "shadow_outline", "has_fpos"), &DistantHorizonNative::cull_outline);
	ClassDB::bind_method(D_METHOD("cull_run_for_row", "hull", "y", "square", "dh_handoff", "ready_cb"), &DistantHorizonNative::cull_run_for_row);
	ClassDB::bind_method(D_METHOD("cull_scan_rows", "hull", "by_row", "runs", "square", "full", "dh_handoff", "ready_cb"), &DistantHorizonNative::cull_scan_rows);
	ClassDB::bind_method(D_METHOD("sort_chunks_by_dist", "chunks", "cam_chunk", "descending"), &DistantHorizonNative::sort_chunks_by_dist);

	ClassDB::bind_method(D_METHOD("ring_sections", "center_chunk", "radius_chunks", "inner_chunks", "quality_name", "dropoff_name"), &DistantHorizonNative::ring_sections);
	ClassDB::bind_method(D_METHOD("sync_sections_diff", "center_chunk", "radius_chunks", "eff_inner", "quality_name", "dropoff_name", "detail_lod_enabled", "sections", "populated_sections"), &DistantHorizonNative::sync_sections_diff);
	ClassDB::bind_method(D_METHOD("lod0_visibility_scan", "sections", "loaded_chunks", "mask_levels", "vis_keys", "vis_incremental", "vis_full"), &DistantHorizonNative::lod0_visibility_scan);
	ClassDB::bind_method(D_METHOD("fill_mask_bytes", "mask_origin", "mask_size", "loaded_chunks", "mask_levels"), &DistantHorizonNative::fill_mask_bytes);
	ClassDB::bind_method(D_METHOD("schedule_scan", "sections", "cam_pos", "frustum", "handoff_urgent"), &DistantHorizonNative::schedule_scan);
	ClassDB::bind_method(D_METHOD("gather_section_src", "mem_chunks", "cache", "cx0", "cy0", "side", "margin"), &DistantHorizonNative::gather_section_src, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("section_uses", "tiles", "protos", "tile_ids", "ent_ids"), &DistantHorizonNative::section_uses);
	ClassDB::bind_method(D_METHOD("runs_have", "runs", "x"), &DistantHorizonNative::runs_have);
	ClassDB::bind_method(D_METHOD("runs_meet", "runs", "a", "b"), &DistantHorizonNative::runs_meet);
	ClassDB::bind_method(D_METHOD("runs_subtract", "x0", "x1", "runs"), &DistantHorizonNative::runs_subtract);
	ClassDB::bind_method(D_METHOD("normalized_runs", "runs"), &DistantHorizonNative::normalized_runs);
	ClassDB::bind_method(D_METHOD("diff_map_runs", "pending_rows", "old_rows", "was_known", "sections"), &DistantHorizonNative::diff_map_runs);
	ClassDB::bind_method(D_METHOD("retiree_ready_scan", "rect", "sections"), &DistantHorizonNative::retiree_ready_scan);
	ClassDB::bind_method(D_METHOD("retiree_ready_indexed", "entry", "sections"), &DistantHorizonNative::retiree_ready_indexed);
	ClassDB::bind_method(D_METHOD("drive_lod_sub_prepare", "sections", "cam_pos", "frustum", "now_ms", "charted_known", "map_old", "charted_sections", "charted_rows", "charted_sec_cache"), &DistantHorizonNative::drive_lod_sub_prepare);
	ClassDB::bind_method(D_METHOD("collect_want_batch", "bucket", "missing_only", "fixed_res", "now_ms", "sub_scan_old", "budget_usec", "scan_resume", "map_old", "charted_known", "charted", "charted_rows", "charted_extra", "missing_chunks", "stale_chunks", "requested_chunks", "in_flight", "mem_chunks", "cache", "cache_on", "cache_get", "cached_region_revs"), &DistantHorizonNative::collect_want_batch);
	ClassDB::bind_method(D_METHOD("collect_want_batch_narrow", "bucket", "missing_only", "fixed_res", "now_ms", "sub_scan_old", "budget_usec", "scan_resume", "map_old", "charted_known", "charted", "charted_rows", "charted_extra", "missing_chunks", "stale_chunks", "requested_chunks", "in_flight", "mem_chunks", "cache", "cache_on", "cache_get", "cached_region_revs", "loaded_chunks"), &DistantHorizonNative::collect_want_batch_narrow);
}
