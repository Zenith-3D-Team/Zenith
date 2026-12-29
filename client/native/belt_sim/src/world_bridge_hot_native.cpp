// SPDX-License-Identifier: GPL-3.0-or-later
#include "world_bridge_hot_native.h"
#include "dict_set.h"

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

using namespace godot;

namespace {

constexpr double TAU_D = 6.28318530717958647692;
constexpr double PLANET_RADIUS_D = 0.9;
constexpr double PLANET_FAR_D = 40.0;
constexpr double PLANET_EDGE_AHEAD_D = 1.17;
constexpr double PLANET_TILT_BEHIND_D = 0.5;

static int64_t variant_to_int_or(const Variant &v, int64_t def) {
	Variant::Type t = v.get_type();
	if (t == Variant::INT) {
		return (int64_t)v;
	}
	if (t == Variant::FLOAT) {
		double d = (double)v;
		if (std::isfinite(d) && std::abs(d) < 9.0e18) {
			return (int64_t)d;
		}
	}
	return def;
}

static double variant_to_double_or(const Variant &v, double def) {
	Variant::Type t = v.get_type();
	if (t == Variant::FLOAT) {
		double d = (double)v;
		return std::isfinite(d) ? d : def;
	}
	if (t == Variant::INT) {
		return (double)((int64_t)v);
	}
	return def;
}

static bool extract_ascii_str(const Variant &tv, char *buf, int cap, int &out_len) {
	Variant::Type vt = tv.get_type();
	String s;
	if (vt == Variant::STRING) {
		s = tv;
	} else if (vt == Variant::STRING_NAME) {
		s = String(tv);
	} else {
		out_len = 0;
		return false;
	}
	int64_t slen = s.length();
	if (slen <= 0 || slen >= cap) {
		out_len = 0;
		return false;
	}
	for (int64_t i = 0; i < slen; i++) {
		char32_t ch = s[(int)i];
		if (ch >= 0x80) {
			out_len = 0;
			return false;
		}
		buf[i] = (char)ch;
	}
	buf[slen] = '\0';
	out_len = (int)slen;
	return true;
}

static inline bool eq_lit(const char *s, int len, const char *lit, int lit_len) {
	return len == lit_len && std::memcmp(s, lit, (size_t)lit_len) == 0;
}

static int single_snap_id(const char *t, int len) {
	if (eq_lit(t, len, "cq", 2)) {
		return 0;
	}
	if (eq_lit(t, len, "al", 2)) {
		return 1;
	}
	if (eq_lit(t, len, "sky", 3)) {
		return 2;
	}
	return -1;
}

static int multi_snap_id(const char *t, int len) {
	if (len != 2) {
		return -1;
	}
	if (t[0] == 'm' && t[1] == 'v') {
		return 0;
	}
	if (t[0] == 'i' && t[1] == 'h') {
		return 1;
	}
	if (t[0] == 'g' && t[1] == 'i') {
		return 2;
	}
	if (t[0] == 'e' && t[1] == 'n') {
		return 3;
	}
	if (t[0] == 'h' && t[1] == 'p') {
		return 4;
	}
	return -1;
}

static inline double sign_gd(double v) {
	if (v > 0.0) {
		return 1.0;
	}
	if (v < 0.0) {
		return -1.0;
	}
	return 0.0;
}

static inline double smoothstep_d(double edge0, double edge1, double x) {
	double t = std::clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0);
	return t * t * (3.0 - 2.0 * t);
}

static inline double wrapf_d(double value, double min_v, double max_v) {
	double range = max_v - min_v;
	if (range == 0.0) {
		return min_v;
	}
	double res = value - range * std::floor((value - min_v) / range);
	if (res >= max_v) {
		res -= range;
	}
	return res;
}

static inline int32_t posmod_i32(int32_t a, int32_t b) {
	int32_t r = a % b;
	return r < 0 ? r + b : r;
}

static inline int64_t distance_along_i64(int64_t ddx, int64_t ddy, int32_t fx, int32_t fy, int32_t behind) {
	int64_t m = (ddx * ddx + ddy * ddy) * 65536LL;
	int64_t dot = ddx * (int64_t)fx + ddy * (int64_t)fy;
	if (dot < 0) {
		m += (int64_t)behind * dot * dot;
	}
	return m >> 16;
}

static inline bool in_lead_pocket_i64(int64_t dx, int64_t dy, int32_t lx, int32_t ly) {
	if (lx == 0 && ly == 0) {
		return false;
	}
	return std::max(std::llabs(dx - (int64_t)lx), std::llabs(dy - (int64_t)ly)) <= 1;
}

static inline int64_t chunk_rank_with_lead_i64(int64_t dx, int64_t dy,
		int32_t fx, int32_t fy, int32_t lx, int32_t ly, int32_t behind, bool walk_mode = true) {
	if (lx == 0 && ly == 0) {
		return distance_along_i64(dx, dy, fx, fy, behind);
	}
	if (!walk_mode) {
		// Exact base (3359b6087) formula for --stream-lookahead-walk=off rollback.
		int64_t lsq = dx * dx + dy * dy;
		return (lsq <= 4) ? lsq : (4 + distance_along_i64(dx - (int64_t)lx, dy - (int64_t)ly, fx, fy, behind));
	}
	// Safety invariant: focus chunk (0,0) and the full JOIN_RINGS (= 2) collar stay strictly ahead
	// of every outer chunk so no lead shift can ever drop or starve the near collar.
	int64_t cheb = std::max(std::llabs(dx), std::llabs(dy));
	if (cheb <= 2) {
		return distance_along_i64(dx, dy, fx, fy, behind);
	}
	int64_t b = std::max<int32_t>(0, behind);
	int64_t f_max = 2LL * (std::min<int64_t>(std::llabs((int64_t)fx), 100000LL) +
			std::min<int64_t>(std::llabs((int64_t)fy), 100000LL));
	int64_t collar_base = 9LL + ((b * f_max * f_max) >> 16);
	return collar_base + distance_along_i64(dx - (int64_t)lx, dy - (int64_t)ly, fx, fy, behind);
}

static inline Vector2i sector_vector_i(int32_t sector, int32_t sectors) {
	if (sectors <= 0) {
		return Vector2i(256, 0);
	}
	double a = (double)sector * TAU_D / (double)sectors;
	return Vector2i((int32_t)std::llround(std::cos(a) * 256.0), (int32_t)std::llround(std::sin(a) * 256.0));
}

static Vector2 hull_row_internal(const Vector2 *pts, int64_t n, double y0, double y1) {
	const double inf = std::numeric_limits<double>::infinity();
	if (n < 4 || !std::isfinite(y0) || !std::isfinite(y1)) {
		return Vector2((real_t)inf, (real_t)(-inf));
	}
	double lo = inf;
	double hi = -inf;
	for (int64_t i = 0; i < n - 1; i++) {
		double ax = (double)pts[i].x;
		double ay = (double)pts[i].y;
		double bx = (double)pts[i + 1].x;
		double by = (double)pts[i + 1].y;
		if (!std::isfinite(ax) || !std::isfinite(ay) || !std::isfinite(bx) || !std::isfinite(by)) {
			continue;
		}
		if (std::max(ay, by) < y0 || std::min(ay, by) > y1) {
			continue;
		}
		double xa = ax;
		double xb = bx;
		if (ay != by) {
			double inv = 1.0 / (by - ay);
			double ta = std::clamp((y0 - ay) * inv, 0.0, 1.0);
			double tb = std::clamp((y1 - ay) * inv, 0.0, 1.0);
			xa = ax + (bx - ax) * ta;
			xb = ax + (bx - ax) * tb;
		}
		double rmin = std::min(xa, xb);
		double rmax = std::max(xa, xb);
		if (rmin < lo) {
			lo = rmin;
		}
		if (rmax > hi) {
			hi = rmax;
		}
	}
	return Vector2((real_t)lo, (real_t)hi);
}

static inline void hull_chunk_run_internal(const Vector2 *pts, int64_t n, int32_t ry, int32_t chunk_size,
		int32_t &out_x0, int32_t &out_x1) {
	double y0 = (double)ry * (double)chunk_size;
	double y1 = (double)(ry + 1) * (double)chunk_size;
	Vector2 span = hull_row_internal(pts, n, y0, y1);
	double sx = (double)span.x;
	double sy = (double)span.y;
	if (!std::isfinite(sx) || !std::isfinite(sy) || sx > sy) {
		out_x0 = 1;
		out_x1 = 0;
		return;
	}
	double inv_c = 1.0 / (double)chunk_size;
	out_x0 = (int32_t)std::ceil(sx * inv_c) - 1;
	out_x1 = (int32_t)std::floor(sy * inv_c);
}

static Array flush_reorder_internal(int64_t now_msec, int64_t expected_r, Dictionary &reorder,
		Dictionary &nack_pending, Dictionary &nack_expired, Dictionary &reorder_gap_ok) {
	Array out;
	if (reorder.is_empty()) {
		return out;
	}
	Array keys_arr = reorder.keys();
	int64_t kn = keys_arr.size();
	std::vector<int64_t> keys;
	keys.reserve((size_t)kn);
	for (int64_t i = 0; i < kn; i++) {
		int64_t k = variant_to_int_or(keys_arr[i], -1);
		if (k >= 0) {
			keys.push_back(k);
		}
	}
	std::sort(keys.begin(), keys.end());
	int64_t prev = expected_r - 1;
	for (int64_t k : keys) {
		if (k > prev + 1) {
			reorder_gap_ok[k] = true;
		}
		prev = k;
		out.append(reorder[k]);
	}
	if (!keys.empty()) {
		int64_t last_k = keys.back();
		Array pend_keys = nack_pending.keys();
		int64_t pn = pend_keys.size();
		for (int64_t i = 0; i < pn; i++) {
			int64_t pk = variant_to_int_or(pend_keys[i], -1);
			if (pk >= 0 && pk < last_k) {
				nack_pending.erase(pend_keys[i]);
				nack_expired[pk] = now_msec;
			}
		}
	}
	reorder.clear();
	return out;
}

static Vector2i lod_ring_offset_internal(int32_t r, int32_t pos) {
	int32_t horiz = 2 * r + 1;
	if (pos < horiz) {
		return Vector2i(pos - r, -r);
	}
	pos -= horiz;
	if (pos < horiz) {
		return Vector2i(pos - r, r);
	}
	pos -= horiz;
	int32_t vert = 2 * r - 1;
	if (pos < vert) {
		return Vector2i(-r, pos - r + 1);
	}
	pos -= vert;
	return Vector2i(r, pos - r + 1);
}

} // namespace

// --- world.gd: Shadow hull & row-run culling ---

Vector2 WorldBridgeHotNative::hull_row(const PackedVector2Array &hull, double y0, double y1) const {
	int64_t n = hull.size();
	if (n < 4 || n > MAX_HULL_VERTS) {
		const double inf = std::numeric_limits<double>::infinity();
		return Vector2((real_t)inf, (real_t)(-inf));
	}
	return hull_row_internal(hull.ptr(), n, y0, y1);
}

bool WorldBridgeHotNative::rect_meets_hull(const Rect2 &rect, const PackedVector2Array &hull) const {
	int64_t n = hull.size();
	if (n < 4 || n > MAX_HULL_VERTS) {
		return false;
	}
	double rx = (double)rect.position.x;
	double ry = (double)rect.position.y;
	double rw = (double)rect.size.x;
	double rh = (double)rect.size.y;
	if (!std::isfinite(rx) || !std::isfinite(ry) || !std::isfinite(rw) || !std::isfinite(rh)) {
		return false;
	}
	const Vector2 *pts = hull.ptr();
	const double inf = std::numeric_limits<double>::infinity();
	double lo_x = inf;
	double lo_y = inf;
	double hi_x = -inf;
	double hi_y = -inf;
	double mid_x = 0.0;
	double mid_y = 0.0;
	int64_t edges = n - 1;
	for (int64_t i = 0; i < edges; i++) {
		double px = (double)pts[i].x;
		double py = (double)pts[i].y;
		if (!std::isfinite(px) || !std::isfinite(py)) {
			return false;
		}
		lo_x = std::min(lo_x, px);
		lo_y = std::min(lo_y, py);
		hi_x = std::max(hi_x, px);
		hi_y = std::max(hi_y, py);
		mid_x += px;
		mid_y += py;
	}
	if (!std::isfinite((double)pts[edges].x) || !std::isfinite((double)pts[edges].y)) {
		return false;
	}
	Rect2 hull_aabb((real_t)lo_x, (real_t)lo_y, (real_t)(hi_x - lo_x), (real_t)(hi_y - lo_y));
	if (!rect.intersects(hull_aabb)) {
		return false;
	}
	mid_x /= (double)edges;
	mid_y /= (double)edges;
	double ex = rx + rw;
	double ey = ry + rh;
	const double cx[4] = { rx, ex, ex, rx };
	const double cy[4] = { ry, ry, ey, ey };
	for (int64_t i = 0; i < edges; i++) {
		double ax = (double)pts[i].x;
		double ay = (double)pts[i].y;
		double edge_x = (double)pts[i + 1].x - ax;
		double edge_y = (double)pts[i + 1].y - ay;
		double nx = edge_y;
		double ny = -edge_x;
		double inner = sign_gd(nx * (mid_x - ax) + ny * (mid_y - ay));
		bool outside = true;
		for (int c = 0; c < 4; c++) {
			double s = sign_gd(nx * (cx[c] - ax) + ny * (cy[c] - ay));
			if (s != -inner) {
				outside = false;
				break;
			}
		}
		if (outside) {
			return false;
		}
	}
	return true;
}

PackedInt32Array WorldBridgeHotNative::hull_chunk_runs(const PackedVector2Array &hull,
		const PackedInt32Array &row_ys, int32_t chunk_size) const {
	PackedInt32Array out;
	if (chunk_size <= 0) {
		return out;
	}
	int64_t rn = row_ys.size();
	if (rn <= 0 || rn > MAX_HULL_VERTS) {
		return out;
	}
	out.resize(rn * 2);
	const int32_t *rys = row_ys.ptr();
	int32_t *dst = out.ptrw();
	int64_t hn = hull.size();
	const Vector2 *pts = hn > 0 ? hull.ptr() : nullptr;
	if (hn > MAX_HULL_VERTS) {
		hn = 0;
	}
	for (int64_t i = 0; i < rn; i++) {
		int32_t x0 = 1;
		int32_t x1 = 0;
		hull_chunk_run_internal(pts, hn, rys[i], chunk_size, x0, x1);
		dst[i * 2] = x0;
		dst[i * 2 + 1] = x1;
	}
	return out;
}

Array WorldBridgeHotNative::shadow_run_diffs(const PackedVector2Array &hull,
		const PackedInt32Array &row_ys, const PackedInt32Array &prev_runs, int32_t chunk_size) const {
	Array res;
	PackedInt32Array new_runs;
	PackedInt32Array diff_spans;
	if (chunk_size <= 0) {
		res.append(new_runs);
		res.append(diff_spans);
		return res;
	}
	int64_t rn = row_ys.size();
	if (rn <= 0 || rn > MAX_HULL_VERTS) {
		res.append(new_runs);
		res.append(diff_spans);
		return res;
	}
	new_runs.resize(rn * 2);
	const int32_t *rys = row_ys.ptr();
	const int32_t *prev = prev_runs.ptr();
	int64_t pn = prev_runs.size();
	int32_t *dst = new_runs.ptrw();
	int64_t hn = hull.size();
	const Vector2 *pts = hn > 0 ? hull.ptr() : nullptr;
	if (hn > MAX_HULL_VERTS) {
		hn = 0;
	}
	for (int64_t i = 0; i < rn; i++) {
		int32_t now_x0 = 1;
		int32_t now_x1 = 0;
		hull_chunk_run_internal(pts, hn, rys[i], chunk_size, now_x0, now_x1);
		dst[i * 2] = now_x0;
		dst[i * 2 + 1] = now_x1;
		int32_t was_x0 = (i * 2 + 1 < pn) ? prev[i * 2] : 1;
		int32_t was_x1 = (i * 2 + 1 < pn) ? prev[i * 2 + 1] : 0;
		if (now_x0 == was_x0 && now_x1 == was_x1) {
			continue;
		}
		bool was_empty = was_x0 > was_x1;
		bool now_empty = now_x0 > now_x1;
		int32_t ry = rys[i];
		if (was_empty) {
			if (!now_empty) {
				diff_spans.append(ry);
				diff_spans.append(now_x0);
				diff_spans.append(now_x1);
			}
		} else if (now_empty) {
			diff_spans.append(ry);
			diff_spans.append(was_x0);
			diff_spans.append(was_x1);
		} else if (was_x1 < now_x0 || now_x1 < was_x0) {
			diff_spans.append(ry);
			diff_spans.append(was_x0);
			diff_spans.append(was_x1);
			diff_spans.append(ry);
			diff_spans.append(now_x0);
			diff_spans.append(now_x1);
		} else {
			int32_t lx0 = std::min(was_x0, now_x0);
			int32_t lx1 = std::max(was_x0, now_x0) - 1;
			if (lx0 <= lx1) {
				diff_spans.append(ry);
				diff_spans.append(lx0);
				diff_spans.append(lx1);
			}
			int32_t rx0 = std::min(was_x1, now_x1) + 1;
			int32_t rx1 = std::max(was_x1, now_x1);
			if (rx0 <= rx1) {
				diff_spans.append(ry);
				diff_spans.append(rx0);
				diff_spans.append(rx1);
			}
		}
	}
	res.append(new_runs);
	res.append(diff_spans);
	return res;
}

PackedVector2Array WorldBridgeHotNative::expand_shadow_points(const PackedVector2Array &pts,
		double pad, const Vector2 &up_sun) const {
	PackedVector2Array out;
	int64_t n = pts.size();
	if (n <= 0 || n > 4096 || !std::isfinite(pad) || !std::isfinite((double)up_sun.x) || !std::isfinite((double)up_sun.y)) {
		return out;
	}
	bool has_sun = ((double)up_sun.x * (double)up_sun.x + (double)up_sun.y * (double)up_sun.y) > 0.01;
	int64_t mult = has_sun ? 8 : 4;
	out.resize(n * mult);
	const Vector2 *src = pts.ptr();
	Vector2 *dst = out.ptrw();
	real_t rpad = (real_t)pad;
	int64_t w = 0;
	for (int64_t i = 0; i < n; i++) {
		Vector2 pt = src[i];
		if (!std::isfinite((double)pt.x) || !std::isfinite((double)pt.y)) {
			continue;
		}
		dst[w++] = Vector2(pt.x - rpad, pt.y - rpad);
		dst[w++] = Vector2(pt.x + rpad, pt.y - rpad);
		dst[w++] = Vector2(pt.x - rpad, pt.y + rpad);
		dst[w++] = Vector2(pt.x + rpad, pt.y + rpad);
		if (has_sun) {
			Vector2 sp = pt + up_sun;
			dst[w++] = Vector2(sp.x - rpad, sp.y - rpad);
			dst[w++] = Vector2(sp.x + rpad, sp.y - rpad);
			dst[w++] = Vector2(sp.x - rpad, sp.y + rpad);
			dst[w++] = Vector2(sp.x + rpad, sp.y + rpad);
		}
	}
	if (w != out.size()) {
		out.resize(w);
	}
	return out;
}

// --- world.gd: Subscription ring diffing, row-runs & queue ranking ---

Vector2i WorldBridgeHotNative::sector_vector(int32_t sector, int32_t sectors) const {
	return sector_vector_i(sector, sectors);
}

int64_t WorldBridgeHotNative::distance_along(const Vector2i &d, const Vector2i &f, int32_t behind) const {
	return distance_along_i64(d.x, d.y, f.x, f.y, behind);
}

int64_t WorldBridgeHotNative::distance_along_lead(const Vector2i &d, const Vector2i &f,
		const Vector2i &lead, int32_t behind) const {
	return chunk_rank_with_lead_i64(d.x, d.y, f.x, f.y, lead.x, lead.y, behind);
}

int64_t WorldBridgeHotNative::chunk_build_rank(const Vector2i &d, const Vector2i &f,
		const Vector2i &lead, bool is_hidden, int32_t behind) const {
	int64_t rank = chunk_rank_with_lead_i64(d.x, d.y, f.x, f.y, lead.x, lead.y, behind);
	if (is_hidden && !in_lead_pocket_i64(d.x, d.y, lead.x, lead.y)) {
		rank += (1LL << 30);
	}
	return rank;
}

Vector2i WorldBridgeHotNative::compute_lookahead_lead(const Vector2 &vel, int32_t radius,
		bool walk_mode, bool prev_active) const {
	if (radius < 3 || !std::isfinite((double)vel.x) || !std::isfinite((double)vel.y)) {
		return Vector2i(0, 0);
	}
	double speed = std::hypot((double)vel.x, (double)vel.y);
	if (!std::isfinite(speed) || speed <= 1e-6) {
		return Vector2i(0, 0);
	}
	double inv = 1.0 / speed;
	if (!walk_mode) {
		// Exact legacy behavior (--stream-lookahead-walk=off): zero below 12.0 tiles/s.
		if (speed <= 12.0) {
			return Vector2i(0, 0);
		}
		int32_t steps = std::min<int32_t>(3, std::max<int32_t>(1, radius / 2));
		return Vector2i(
				(int32_t)std::llround(((double)vel.x * inv) * (double)steps),
				(int32_t)std::llround(((double)vel.y * inv) * (double)steps));
	}
	// Walk-speed lookahead (--stream-lookahead-walk=on) with hysteresis (engage >= 5.5,
	// disengage < 4.5 tiles/s) and smooth ramp from walking (clamped to min(2, radius/2))
	// up to flight speeds (clamped to min(3, radius/2)).
	static constexpr double kWalkOn = 5.5;
	static constexpr double kWalkOff = 4.5;
	bool active = prev_active ? (speed >= kWalkOff) : (speed >= kWalkOn);
	if (!active) {
		return Vector2i(0, 0);
	}
	int32_t max_walk = std::min<int32_t>(2, std::max<int32_t>(1, radius / 2));
	int32_t max_fast = std::min<int32_t>(3, std::max<int32_t>(1, radius / 2));
	double f_steps = 1.0;
	if (speed <= 12.0) {
		double t = std::clamp((speed - kWalkOn) / 4.0, 0.0, 1.0);
		f_steps = 1.0 + t * (double)(max_walk - 1);
	} else {
		double t = std::clamp((speed - 12.0) / 8.0, 0.0, 1.0);
		f_steps = (double)max_walk + t * (double)(max_fast - max_walk);
	}
	int32_t cap = (speed <= 12.0) ? max_walk : max_fast;
	int32_t lx = std::clamp((int32_t)std::llround(((double)vel.x * inv) * f_steps), -cap, cap);
	int32_t ly = std::clamp((int32_t)std::llround(((double)vel.y * inv) * f_steps), -cap, cap);
	return Vector2i(lx, ly);
}

Vector2 WorldBridgeHotNative::compute_sector_bias(const Vector2 &vel, bool lookahead_on,
		bool walk_mode, bool prev_active, double moving_speed) const {
	if (!std::isfinite((double)vel.x) || !std::isfinite((double)vel.y) || !std::isfinite(moving_speed)) {
		return Vector2(0.0f, 0.0f);
	}
	double speed = std::hypot((double)vel.x, (double)vel.y);
	if (!std::isfinite(speed) || speed <= moving_speed || speed <= 1e-6) {
		return Vector2(0.0f, 0.0f);
	}
	double weight = 1.0;
	if (lookahead_on) {
		if (!walk_mode) {
			if (speed > 12.0) {
				weight = 2.5;
			}
		} else {
			static constexpr double kWalkOn = 5.5;
			static constexpr double kWalkOff = 4.5;
			bool active = prev_active ? (speed >= kWalkOff) : (speed >= kWalkOn);
			if (active) {
				double t = std::clamp((speed - kWalkOn) / 3.5, 0.0, 1.0);
				weight = 1.8 + 0.7 * t;
			}
		}
	}
	double scale = weight / speed;
	return Vector2((real_t)((double)vel.x * scale), (real_t)((double)vel.y * scale));
}

Array WorldBridgeHotNative::square_rows(const Vector2i &center, int32_t radius, const Array &list) const {
	Array rows;
	if (radius < 0 || radius > MAX_SUB_RADIUS) {
		return rows;
	}
	int32_t side = radius * 2 + 1;
	std::vector<uint8_t> grid((size_t)side * (size_t)side, 0);
	int64_t ln = list.size();
	for (int64_t i = 0; i < ln; i++) {
		Variant v = list[i];
		if (v.get_type() != Variant::VECTOR2I) {
			continue;
		}
		Vector2i c = v;
		int32_t dx = c.x - center.x + radius;
		int32_t dy = c.y - center.y + radius;
		if (dx >= 0 && dx < side && dy >= 0 && dy < side) {
			grid[(size_t)dy * (size_t)side + (size_t)dx] = 1;
		}
	}
	for (int32_t dy = 0; dy < side; dy++) {
		const uint8_t *row_ptr = &grid[(size_t)dy * (size_t)side];
		Array row;
		int32_t x = 0;
		while (x < side) {
			while (x < side && row_ptr[x] == 0) {
				x++;
			}
			if (x >= side) {
				break;
			}
			int32_t stop = x + 1;
			while (stop < side && row_ptr[stop] != 0) {
				stop++;
			}
			if (row.is_empty()) {
				row.append(center.y - radius + dy);
			}
			row.append(center.x - radius + x);
			row.append(stop - x);
			x = stop;
		}
		if (!row.is_empty()) {
			rows.append(row);
		}
	}
	return rows;
}

Array WorldBridgeHotNative::square_rows_from_rows(const Vector2i &center, int32_t radius, const Array &row_grid) const {
	Array rows;
	if (radius < 0 || radius > MAX_SUB_RADIUS) {
		return rows;
	}
	int32_t side = radius * 2 + 1;
	if (row_grid.size() != side) {
		return rows;
	}
	for (int32_t dy = 0; dy < side; dy++) {
		Variant rv = row_grid[dy];
		if (rv.get_type() != Variant::PACKED_BYTE_ARRAY) {
			continue;
		}
		PackedByteArray pba = rv;
		if (pba.size() < side) {
			continue;
		}
		const uint8_t *ptr = pba.ptr();
		Array row;
		int32_t x = 0;
		while (x < side) {
			while (x < side && ptr[x] == 0) {
				x++;
			}
			if (x >= side) {
				break;
			}
			int32_t stop = x + 1;
			while (stop < side && ptr[stop] != 0) {
				stop++;
			}
			if (row.is_empty()) {
				row.append(center.y - radius + dy);
			}
			row.append(center.x - radius + x);
			row.append(stop - x);
			x = stop;
		}
		if (!row.is_empty()) {
			rows.append(row);
		}
	}
	return rows;
}

Dictionary WorldBridgeHotNative::sub_ring_diff_and_shift(const Vector2i &old_center, const Vector2i &new_center,
		int32_t radius, const Array &row_grid) const {
	Dictionary out;
	PackedInt32Array dropped;
	Array next_rows;
	if (radius < 0 || radius > MAX_SUB_RADIUS) {
		out["dropped"] = dropped;
		out["rows"] = next_rows;
		return out;
	}
	int32_t side = radius * 2 + 1;
	if (row_grid.size() != side) {
		out["dropped"] = dropped;
		out["rows"] = next_rows;
		return out;
	}
	int32_t sx = new_center.x - old_center.x;
	int32_t sy = new_center.y - old_center.y;
	int32_t y_keep0 = std::max<int32_t>(0, sy);
	int32_t y_keep1 = std::min<int32_t>(side, side + sy);
	int32_t x_keep0 = std::max<int32_t>(0, sx);
	int32_t x_keep1 = std::min<int32_t>(side, side + sx);
	int32_t ox0 = old_center.x - radius;
	int32_t oy0 = old_center.y - radius;

	for (int32_t old_dy = 0; old_dy < side; old_dy++) {
		Variant rv = row_grid[old_dy];
		if (rv.get_type() != Variant::PACKED_BYTE_ARRAY) {
			continue;
		}
		PackedByteArray pba = rv;
		if (pba.size() < side) {
			continue;
		}
		const uint8_t *ptr = pba.ptr();
		if (old_dy < y_keep0 || old_dy >= y_keep1) {
			for (int32_t x = 0; x < side; x++) {
				if (ptr[x] != 0) {
					dropped.append(ox0 + x);
					dropped.append(oy0 + old_dy);
				}
			}
		} else {
			for (int32_t x = 0; x < x_keep0; x++) {
				if (ptr[x] != 0) {
					dropped.append(ox0 + x);
					dropped.append(oy0 + old_dy);
				}
			}
			for (int32_t x = x_keep1; x < side; x++) {
				if (ptr[x] != 0) {
					dropped.append(ox0 + x);
					dropped.append(oy0 + old_dy);
				}
			}
		}
	}

	next_rows.resize(side);
	for (int32_t new_dy = 0; new_dy < side; new_dy++) {
		int32_t old_dy = new_dy + sy;
		PackedByteArray nr;
		nr.resize(side);
		uint8_t *dst = nr.ptrw();
		std::memset(dst, 0, (size_t)side);
		if (old_dy >= 0 && old_dy < side) {
			Variant rv = row_grid[old_dy];
			if (rv.get_type() == Variant::PACKED_BYTE_ARRAY) {
				PackedByteArray old_pba = rv;
				if (old_pba.size() >= side) {
					const uint8_t *src = old_pba.ptr();
					if (sx == 0) {
						std::memcpy(dst, src, (size_t)side);
					} else if (sx > 0 && sx < side) {
						std::memcpy(dst, src + sx, (size_t)(side - sx));
					} else if (sx < 0 && -sx < side) {
						std::memcpy(dst + (-sx), src, (size_t)(side + sx));
					}
				}
			}
		}
		next_rows[new_dy] = nr;
	}
	out["dropped"] = dropped;
	out["rows"] = next_rows;
	return out;
}

Dictionary WorldBridgeHotNative::sub_pick_from_order(const PackedInt32Array &ord_flat, const Array &row_grid,
		const Vector2i &center, int32_t radius, int32_t cursor, int32_t lim, int32_t max_pick) const {
	Dictionary out;
	PackedInt32Array picked;
	if (radius < 0 || radius > MAX_SUB_RADIUS || cursor < 0 || max_pick <= 0) {
		out["cursor"] = std::max<int32_t>(0, cursor);
		out["picked"] = picked;
		return out;
	}
	int32_t side = radius * 2 + 1;
	if (row_grid.size() != side) {
		out["cursor"] = cursor;
		out["picked"] = picked;
		return out;
	}
	int32_t total = (int32_t)(ord_flat.size() / 2);
	int32_t end = std::min<int32_t>(lim, total);
	if (cursor >= end) {
		out["cursor"] = cursor;
		out["picked"] = picked;
		return out;
	}
	std::vector<PackedByteArray> rows_hold((size_t)side);
	std::vector<const uint8_t *> row_ptrs((size_t)side, nullptr);
	for (int32_t dy = 0; dy < side; dy++) {
		Variant rv = row_grid[dy];
		if (rv.get_type() == Variant::PACKED_BYTE_ARRAY) {
			rows_hold[(size_t)dy] = rv;
			if (rows_hold[(size_t)dy].size() >= side) {
				row_ptrs[(size_t)dy] = rows_hold[(size_t)dy].ptr();
			}
		}
	}
	const int32_t *ord = ord_flat.ptr();
	int32_t count = 0;
	int32_t cur = cursor;
	while (cur < end && count < max_pick) {
		int32_t ox = ord[cur * 2];
		int32_t oy = ord[cur * 2 + 1];
		cur++;
		int32_t dx = ox + radius;
		int32_t dy = oy + radius;
		if (dx < 0 || dx >= side || dy < 0 || dy >= side) {
			continue;
		}
		const uint8_t *rp = row_ptrs[(size_t)dy];
		if (rp == nullptr || rp[dx] != 0) {
			continue;
		}
		picked.append(center.x + ox);
		picked.append(center.y + oy);
		count++;
	}
	out["cursor"] = cur;
	out["picked"] = picked;
	return out;
}

PackedInt32Array WorldBridgeHotNative::prio_order_packed(int32_t radius, int32_t sector, const Vector2i &lead,
		int32_t sectors, int32_t behind, bool walk_mode) const {
	PackedInt32Array out;
	if (radius < 0 || radius > MAX_SUB_RADIUS) {
		return out;
	}
	int32_t side = radius * 2 + 1;
	size_t total = (size_t)side * (size_t)side;
	Vector2i f = (sector >= 0) ? sector_vector_i(sector, sectors) : Vector2i(0, 0);
	struct Item {
		int64_t rank;
		int32_t idx;
		int32_t dx;
		int32_t dy;
	};
	std::vector<Item> items;
	items.reserve(total);
	int32_t idx = 0;
	for (int32_t dy = -radius; dy <= radius; dy++) {
		for (int32_t dx = -radius; dx <= radius; dx++) {
			int64_t r = chunk_rank_with_lead_i64(dx, dy, f.x, f.y, lead.x, lead.y, behind, walk_mode);
			items.push_back({ r, idx++, dx, dy });
		}
	}
	std::sort(items.begin(), items.end(), [](const Item &a, const Item &b) {
		if (a.rank != b.rank) {
			return a.rank < b.rank;
		}
		return a.idx < b.idx;
	});
	out.resize((int64_t)total * 2);
	int32_t *dst = out.ptrw();
	for (size_t i = 0; i < total; i++) {
		dst[i * 2] = items[i].dx;
		dst[i * 2 + 1] = items[i].dy;
	}
	return out;
}

Array WorldBridgeHotNative::rank_order_chunks(const Array &cs, const Vector2i &center, const Vector2i &wanted_f,
		const Dictionary &live_a, const Dictionary &live_b, const Dictionary &hidden_map,
		bool live_on, int32_t behind, const Vector2i &lead) const {
	int64_t n = cs.size();
	Array out;
	if (n <= 0) {
		return out;
	}
	struct KeyIdx {
		uint64_t key;
		int32_t idx;
	};
	std::vector<KeyIdx> keys;
	keys.reserve((size_t)n);
	bool check_hidden = !hidden_map.is_empty();
	bool check_live = live_on && (!live_a.is_empty() || !live_b.is_empty());
	for (int64_t i = 0; i < n; i++) {
		Variant v = cs[i];
		Vector2i c;
		if (v.get_type() == Variant::VECTOR2I) {
			c = v;
		}
		bool is_live = check_live && (live_a.has(v) || live_b.has(v));
		int64_t dx = (int64_t)c.x - (int64_t)center.x;
		int64_t dy = (int64_t)c.y - (int64_t)center.y;
		int64_t rank = chunk_rank_with_lead_i64(dx, dy, wanted_f.x, wanted_f.y, lead.x, lead.y, behind);
		if (check_hidden && hidden_map.has(v) && !in_lead_pocket_i64(dx, dy, lead.x, lead.y)) {
			rank += (1LL << 30);
		}
		if (rank < 0) {
			rank = 0;
		}
		uint64_t packed = ((uint64_t)(is_live ? 0 : 1) << 62) | ((uint64_t)rank << 20) | (uint64_t)(i & 0xfffffLL);
		keys.push_back({ packed, (int32_t)i });
	}
	std::sort(keys.begin(), keys.end(), [](const KeyIdx &a, const KeyIdx &b) {
		return a.key < b.key;
	});
	out.resize(n);
	for (int64_t i = 0; i < n; i++) {
		out[i] = cs[keys[(size_t)i].idx];
	}
	return out;
}

PackedInt32Array WorldBridgeHotNative::select_warm_evictions(const Dictionary &warm,
		const Vector2i &sq_center, int32_t sq_radius, int32_t max_rings, int32_t limit,
		const Array &hidden_maps, const Variant &chunks_map, bool shrink_low_mem) const {
	PackedInt32Array evict_out;
	if (warm.is_empty()) {
		return evict_out;
	}
	Array keys = warm.keys();
	Array vals = warm.values();
	int64_t n = keys.size();
	bool vals_aligned = (vals.size() == n);
	bool check_chunks = (chunks_map.get_type() == Variant::DICTIONARY);
	Dictionary cmap;
	if (check_chunks) {
		set_dict(cmap, chunks_map);
	}

	struct WarmCandidate {
		int64_t leave_msec;
		int32_t x;
		int32_t y;
		int32_t key_idx;
		uint8_t hidden;
	};
	std::vector<WarmCandidate> survivors;
	survivors.reserve((size_t)n);

	int64_t cx0 = (int64_t)sq_center.x;
	int64_t cy0 = (int64_t)sq_center.y;
	int64_t rad64 = (int64_t)sq_radius;
	int64_t max_r64 = (int64_t)max_rings;

	for (int64_t i = 0; i < n; i++) {
		Variant kv = keys[i];
		if (kv.get_type() != Variant::VECTOR2I) {
			continue;
		}
		Vector2i c = kv;
		int64_t dx = (int64_t)c.x - cx0;
		int64_t dy = (int64_t)c.y - cy0;
		if (dx < 0) {
			dx = -dx;
		}
		if (dy < 0) {
			dy = -dy;
		}
		int64_t past = std::max(dx, dy) - rad64;
		if ((max_rings >= 0 && past > max_r64) || (check_chunks && !cmap.has(kv))) {
			evict_out.append(c.x);
			evict_out.append(c.y);
			continue;
		}
		Variant vv = vals_aligned ? vals[i] : warm[kv];
		int64_t msec = variant_to_int_or(vv, 0);
		survivors.push_back({ msec, c.x, c.y, (int32_t)i, 0 });
	}

	int64_t surv_n = (int64_t)survivors.size();
	int64_t eff_limit = std::max<int64_t>(0, (int64_t)limit);
	if (shrink_low_mem) {
		int64_t low_lim = (int64_t)((double)surv_n * 0.75);
		if (low_lim < eff_limit) {
			eff_limit = low_lim;
		}
	}
	if (surv_n <= eff_limit) {
		return evict_out;
	}

	std::vector<Dictionary> active_hidden;
	int64_t hmn = hidden_maps.size();
	active_hidden.reserve((size_t)hmn);
	for (int64_t i = 0; i < hmn; i++) {
		Variant hv = hidden_maps[i];
		if (hv.get_type() == Variant::DICTIONARY) {
			Dictionary hd = hv;
			if (!hd.is_empty()) {
				active_hidden.push_back(hd);
			}
		}
	}
	if (!active_hidden.empty()) {
		for (WarmCandidate &cand : survivors) {
			Variant kv = keys[cand.key_idx];
			for (const Dictionary &hd : active_hidden) {
				if (hd.has(kv)) {
					cand.hidden = 1;
					break;
				}
			}
		}
	}

	auto cmp = [](const WarmCandidate &a, const WarmCandidate &b) -> bool {
		if (a.hidden != b.hidden) {
			return a.hidden > b.hidden;
		}
		if (a.leave_msec != b.leave_msec) {
			return a.leave_msec < b.leave_msec;
		}
		if (a.x != b.x) {
			return a.x < b.x;
		}
		return a.y < b.y;
	};

	int64_t to_evict = surv_n - eff_limit;
	if (to_evict < surv_n) {
		std::nth_element(survivors.begin(), survivors.begin() + to_evict, survivors.end(), cmp);
		std::sort(survivors.begin(), survivors.begin() + to_evict, cmp);
	} else {
		std::sort(survivors.begin(), survivors.end(), cmp);
	}

	int64_t base = evict_out.size();
	evict_out.resize(base + to_evict * 2);
	int32_t *dst = evict_out.ptrw() + base;
	for (int64_t i = 0; i < to_evict; i++) {
		dst[i * 2] = survivors[(size_t)i].x;
		dst[i * 2 + 1] = survivors[(size_t)i].y;
	}
	return evict_out;
}

// --- world.gd: LOD band sweeps, priority scoring & hydration index math ---

double WorldBridgeHotNative::lod_motion_speed(const Vector3 &at, const Vector3 &prev,
		double p, double prev_p, double delta, double zoom_ref) const {
	if (!std::isfinite(delta) || delta <= 0.0) {
		return 0.0;
	}
	if (!std::isfinite((double)at.x) || !std::isfinite((double)at.y) || !std::isfinite((double)at.z) ||
			!std::isfinite((double)prev.x) || !std::isfinite((double)prev.y) || !std::isfinite((double)prev.z)) {
		return 0.0;
	}
	double dx = (double)at.x - (double)prev.x;
	double dy = (double)at.y - (double)prev.y;
	double dz = (double)at.z - (double)prev.z;
	double v = std::sqrt(dx * dx + dy * dy + dz * dz) / delta;
	if (std::isfinite(p) && std::isfinite(prev_p) && p > 0.0 && prev_p > 0.0) {
		double ref = std::isfinite(zoom_ref) ? zoom_ref : 32.0;
		v += std::abs(p / prev_p - 1.0) / delta * std::max(std::abs((double)at.y), ref);
	}
	return std::isfinite(v) ? v : 0.0;
}

Vector2i WorldBridgeHotNative::lod_ring_offset(int32_t r, int32_t pos) const {
	if (r < 1 || r > MAX_RING_RADIUS || pos < 0) {
		return Vector2i(0, 0);
	}
	int32_t total = 8 * r;
	return lod_ring_offset_internal(r, pos % total);
}

PackedInt32Array WorldBridgeHotNative::lod_ring_offsets(int32_t r, int32_t start_pos, int32_t count) const {
	PackedInt32Array out;
	if (r < 1 || r > MAX_RING_RADIUS || start_pos < 0 || count <= 0) {
		return out;
	}
	int32_t total = 8 * r;
	int32_t n = std::min<int32_t>(count, 65536);
	out.resize(n * 2);
	int32_t *dst = out.ptrw();
	for (int32_t i = 0; i < n; i++) {
		Vector2i off = lod_ring_offset_internal(r, (start_pos + i) % total);
		dst[i * 2] = off.x;
		dst[i * 2 + 1] = off.y;
	}
	return out;
}

PackedInt32Array WorldBridgeHotNative::lod_due_bands(const PackedFloat64Array &band_buf, const Vector3 &at,
		double p, bool ortho, int32_t gen, int64_t now_msec, double high, int32_t reach,
		int32_t chunk_size, int32_t gen_msec, double look_again) const {
	PackedInt32Array due;
	int64_t sz = band_buf.size();
	if (sz <= 0 || (sz % 9) != 0) {
		return due;
	}
	if (!std::isfinite((double)at.x) || !std::isfinite((double)at.y) || !std::isfinite((double)at.z) ||
			!std::isfinite(p) || !std::isfinite(high) || !std::isfinite(look_again) || chunk_size <= 0) {
		return due;
	}
	int64_t nb = sz / 9;
	const double *buf = band_buf.ptr();
	for (int64_t k = 0; k < nb; k++) {
		int64_t off = k * 9;
		int32_t b_lo = (int32_t)buf[off];
		int32_t b_ring = (int32_t)buf[off + 1];
		if (b_lo > reach && b_ring < 0) {
			continue;
		}
		bool b_ortho = buf[off + 6] != 0.0;
		int32_t b_gen = (int32_t)buf[off + 7];
		int64_t b_msec = (int64_t)buf[off + 8];
		double b_p = buf[off + 5];
		bool is_due = false;
		if (b_ortho != ortho) {
			is_due = true;
		} else if (b_gen != gen && now_msec - b_msec >= (int64_t)gen_msec) {
			is_due = true;
		} else {
			double moved = 0.0;
			if (!std::isfinite(b_p)) {
				is_due = true;
			} else if (b_p > 0.0) {
				moved = std::abs(p / b_p - 1.0);
			} else if (p != b_p) {
				is_due = true;
			}
			if (!is_due && !ortho) {
				double bx = buf[off + 2];
				double by = buf[off + 3];
				double bz = buf[off + 4];
				if (!std::isfinite(bx) || !std::isfinite(by) || !std::isfinite(bz)) {
					is_due = true;
				} else {
					double flat_d = std::max((double)(b_lo - 1) * (double)chunk_size, 0.0);
					double dx = (double)at.x - bx;
					double dy = (double)at.y - by;
					double dz = (double)at.z - bz;
					double dist = std::sqrt(dx * dx + dy * dy + dz * dz);
					double denom = std::max(std::sqrt(flat_d * flat_d + high * high), 1.0);
					moved += dist / denom;
				}
			}
			if (!is_due && moved > look_again) {
				is_due = true;
			}
		}
		if (is_due) {
			due.append((int32_t)k);
		}
	}
	return due;
}

PackedInt32Array WorldBridgeHotNative::compute_xi_cursors(const PackedInt32Array &xi, int32_t xe_size,
		int32_t n, int32_t slice_size) const {
	PackedInt32Array out;
	if (slice_size <= 0 || n <= 0 || n > 10000000) {
		return out;
	}
	int32_t nx = std::min<int32_t>((int32_t)xi.size(), std::max<int32_t>(0, xe_size));
	const int32_t *xptr = nx > 0 ? xi.ptr() : nullptr;
	int32_t x = 0;
	int32_t next_i = 0;
	int32_t b = 0;
	while (b < n) {
		out.append(x);
		b += slice_size;
		int32_t lim = std::min<int32_t>(b, n);
		while (x < nx && xptr[x] >= next_i && xptr[x] < lim) {
			next_i = xptr[x] + 1;
			x++;
		}
		next_i = std::max<int32_t>(next_i, lim);
	}
	return out;
}

PackedInt32Array WorldBridgeHotNative::hydrate_step_plan(int32_t step, int32_t num_msgs, int32_t num_deltas,
		int32_t num_decs, int32_t ri, int32_t ents_count, int32_t slice_size, bool is_sliced) const {
	// Returns [kind_id, from, to, next_ri, next_step, finished]
	// kind_id: 0=chunk, 1=ents, 2=ents_slice, 3=delta, 4=dec
	PackedInt32Array out;
	out.resize(6);
	int32_t *dst = out.ptrw();
	int32_t kind_id = 0;
	if (step == 0) {
		kind_id = 0;
	} else if (step < num_msgs) {
		kind_id = is_sliced ? 2 : 1;
	} else if (step < num_msgs + num_deltas) {
		kind_id = 3;
	} else {
		kind_id = 4;
	}
	int32_t from = std::max<int32_t>(0, ri);
	int32_t ssz = std::max<int32_t>(1, slice_size);
	int32_t to = std::min<int32_t>(from + ssz, std::max<int32_t>(0, ents_count));
	int32_t next_ri = ri;
	int32_t next_step = step;
	int32_t finished = 0;
	if (step > 0 && step < num_msgs && is_sliced && to < ents_count) {
		next_ri = to;
	} else {
		next_ri = 0;
		next_step = step + 1;
		int32_t total_steps = num_msgs + num_deltas + num_decs;
		if (next_step >= total_steps) {
			finished = 1;
		}
	}
	dst[0] = kind_id;
	dst[1] = from;
	dst[2] = to;
	dst[3] = next_ri;
	dst[4] = next_step;
	dst[5] = finished;
	return out;
}

Array WorldBridgeHotNative::prioritize_states(const Array &st_lists, int32_t st_at, int32_t st_i,
		const Vector2i &center, const Dictionary &entities, int32_t near_rings) const {
	Array near_arr;
	Array outer_arr;
	int64_t ln = st_lists.size();
	int64_t start_j = std::max<int64_t>(0, (int64_t)st_at);
	for (int64_t j = start_j; j < ln; j++) {
		Variant lv = st_lists[j];
		// A list is packed as the binary `st` gives it (int32 or int64), or a plain Array from JSON.
		Variant::Type lt = lv.get_type();
		Array list;
		PackedInt32Array list32;
		PackedInt64Array list64;
		int64_t lsz = 0;
		if (lt == Variant::PACKED_INT32_ARRAY) {
			list32 = lv;
			lsz = list32.size();
		} else if (lt == Variant::PACKED_INT64_ARRAY) {
			list64 = lv;
			lsz = list64.size();
		} else if (lt == Variant::ARRAY) {
			list = lv;
			lsz = list.size();
		} else {
			continue;
		}
		const int32_t *d32 = list32.ptr();
		const int64_t *d64 = list64.ptr();
		int64_t i = (j == (int64_t)st_at) ? std::max<int64_t>(0, (int64_t)st_i) : 0;
		while (i + 1 < lsz) {
			int64_t unit, state;
			if (lt == Variant::PACKED_INT32_ARRAY) {
				unit = d32[i];
				state = d32[i + 1];
			} else if (lt == Variant::PACKED_INT64_ARRAY) {
				unit = d64[i];
				state = d64[i + 1];
			} else {
				unit = variant_to_int_or(list[i], 0);
				state = variant_to_int_or(list[i + 1], 0);
			}
			i += 2;
			bool is_near = false;
			if (entities.has(unit)) {
				Variant rv = entities[unit];
				if (rv.get_type() == Variant::OBJECT) {
					Object *obj = rv;
					if (obj != nullptr) {
						Variant cv = obj->get("chunk");
						if (cv.get_type() == Variant::VECTOR2I) {
							Vector2i cc = cv;
							int32_t d = std::max(std::abs(cc.x - center.x), std::abs(cc.y - center.y));
							is_near = d <= near_rings;
						}
					}
				}
			}
			if (is_near) {
				near_arr.append(unit);
				near_arr.append(state);
			} else {
				outer_arr.append(unit);
				outer_arr.append(state);
			}
		}
	}
	Array next_lists;
	if (!near_arr.is_empty()) {
		next_lists.append(near_arr);
	}
	if (!outer_arr.is_empty()) {
		next_lists.append(outer_arr);
	}
	return next_lists;
}

// --- bridge.gd: Reorder window, NACK list packing & batch coalescing ---

Variant WorldBridgeHotNative::check_reliable_seq_step(const Dictionary &msg, const String &t, int64_t now_msec,
		int64_t expected_r, bool seq_connected, bool seq_world_ready, bool world_ready,
		int32_t prio_barriers, bool nack_enabled, bool resync_guard, int32_t max_gap,
		int32_t nack_grace_msec, Dictionary nack_pending, Dictionary nack_expired,
		Dictionary reorder_gap_ok) const {
	// Fast scalar codes:
	//   3: accepted, state unchanged (dg or no "r" while seq_connected)
	//   1: accepted, expected_r = r + 1
	//   2: accepted, expected_r = r + 1, seq_world_ready = true ("ready")
	//   0: rejected, no resync
	//  -1: rejected, request_resync(true)
	// Array: [accepted, next_expected_r, next_seq_conn, next_seq_ready, is_welcome, nack_missing, resync_mode, d_hits, d_drops, d_gaps]
	if (t == "dg") {
		return int64_t(3);
	}
	if (!msg.has("r")) {
		return int64_t(seq_connected ? 3 : 0);
	}
	int64_t r = variant_to_int_or(msg["r"], -1);
	if (r < 1 || (seq_connected && (r - expected_r > 1000000LL))) {
		return int64_t(0);
	}
	if (t == "welcome") {
		nack_pending.clear();
		nack_expired.clear();
		Array res;
		res.resize(10);
		res[0] = true;
		res[1] = r + 1;
		res[2] = true;
		res[3] = false;
		res[4] = true;
		res[5] = Array();
		res[6] = -1;
		res[7] = 0;
		res[8] = 0;
		res[9] = 0;
		return res;
	}
	if (!seq_connected) {
		return int64_t(0);
	}
	if (r < expected_r) {
		if (nack_enabled && nack_pending.erase(r)) {
			Array res;
			res.resize(10);
			res[0] = true;
			res[1] = expected_r;
			res[2] = seq_connected;
			res[3] = seq_world_ready;
			res[4] = false;
			res[5] = Array();
			res[6] = -1;
			res[7] = 1;
			res[8] = 0;
			res[9] = 0;
			return res;
		}
		if (nack_enabled && nack_expired.has(r)) {
			int64_t exp_at = variant_to_int_or(nack_expired[r], 0);
			nack_expired.erase(r);
			if (now_msec - exp_at <= (int64_t)nack_grace_msec) {
				Array res;
				res.resize(10);
				res[0] = false;
				res[1] = expected_r;
				res[2] = seq_connected;
				res[3] = seq_world_ready;
				res[4] = false;
				res[5] = Array();
				res[6] = -1;
				res[7] = 0;
				res[8] = 1;
				res[9] = 0;
				return res;
			}
		}
		return int64_t(-1);
	}
	if (r == expected_r) {
		return int64_t(t == "ready" ? 2 : 1);
	}
	// r > expected_r
	if (reorder_gap_ok.erase(r)) {
		return int64_t(t == "ready" ? 2 : 1);
	}
	int32_t bounded_gap = std::clamp<int32_t>(max_gap, 0, MAX_NACK_GAP);
	bool seq_ready = seq_world_ready || (world_ready && prio_barriers == 0);
	Array missing;
	int32_t resync_mode = -1;
	if (nack_enabled && seq_ready && (r - expected_r <= (int64_t)bounded_gap)) {
		for (int64_t m = expected_r; m < r; m++) {
			nack_pending[m] = now_msec;
			missing.append(m);
		}
	} else {
		resync_mode = seq_ready ? 0 : 1;
	}
	Array res;
	res.resize(10);
	res[0] = true;
	res[1] = r + 1;
	res[2] = seq_connected;
	res[3] = seq_world_ready || (t == "ready");
	res[4] = false;
	res[5] = missing;
	res[6] = resync_mode;
	res[7] = 0;
	res[8] = 0;
	res[9] = 1;
	return res;
}

Variant WorldBridgeHotNative::reorder_step(const Dictionary &msg, const String &t, int32_t length, int64_t usec,
		int64_t now_msec, int64_t expected_r, bool seq_connected, bool seq_world_ready,
		bool world_ready, int32_t prio_barriers, bool nack_enabled, bool reliable_reorder,
		int32_t max_gap, int32_t reorder_max, Dictionary reorder, int64_t reorder_high,
		int64_t reorder_since, Dictionary nack_pending, Dictionary nack_expired,
		Dictionary reorder_gap_ok) const {
	// Fast scalar codes:
	//   0: pass through [msg, length, usec]
	//   1: pass through [msg, length, usec], nack_hits += 1
	//   2: duplicate held -> emit []
	//   3: welcome -> clear reorder & reorder_gap_ok, reorder_high = 0, emit [msg, length, usec]
	// Array: [mode(0=emit out,1=emit []), out_entries, nack_missing, next_high, next_since, d_hits, d_gaps, d_reordered, d_flushes, resync_mode]
	if (!reliable_reorder || !nack_enabled || t == "dg" || !msg.has("r")) {
		return int64_t(0);
	}
	if (t == "welcome") {
		reorder.clear();
		reorder_gap_ok.clear();
		return int64_t(3);
	}
	int64_t r = variant_to_int_or(msg["r"], -1);
	if (r < 1 || !seq_connected || (r - expected_r > 1000000LL) || r < expected_r) {
		return int64_t(0);
	}
	if (r == expected_r) {
		bool hit = nack_pending.erase(r);
		if (reorder.is_empty()) {
			return int64_t(hit ? 1 : 0);
		}
		Array out;
		Array self_entry;
		self_entry.resize(3);
		self_entry[0] = msg;
		self_entry[1] = length;
		self_entry[2] = usec;
		out.append(self_entry);
		int64_t nx = r + 1;
		while (reorder.has(nx)) {
			out.append(reorder[nx]);
			reorder.erase(nx);
			nx++;
		}
		int64_t next_high = reorder.is_empty() ? 0 : reorder_high;
		Array res;
		res.resize(10);
		res[0] = 0;
		res[1] = out;
		res[2] = Array();
		res[3] = next_high;
		res[4] = reorder_since;
		res[5] = hit ? 1 : 0;
		res[6] = 0;
		res[7] = out.size() - 1;
		res[8] = 0;
		res[9] = -1;
		return res;
	}
	// r > expected_r
	if (reorder.has(r)) {
		return int64_t(2);
	}
	int32_t bounded_gap = std::clamp<int32_t>(max_gap, 0, MAX_NACK_GAP);
	int32_t bounded_rmax = std::clamp<int32_t>(reorder_max, 1, MAX_REORDER_SIZE);
	bool seq_ready = seq_world_ready || (world_ready && prio_barriers == 0);
	if (!seq_ready || (r - expected_r > (int64_t)bounded_gap) || (reorder.size() >= (int64_t)bounded_rmax)) {
		if (reorder.is_empty()) {
			return int64_t(0);
		}
		int64_t last = std::max<int64_t>(reorder_high, expected_r - 1);
		Array given = flush_reorder_internal(now_msec, expected_r, reorder, nack_pending, nack_expired, reorder_gap_ok);
		if (r > last + 1) {
			reorder_gap_ok[r] = true;
		}
		Array pend_keys = nack_pending.keys();
		int64_t pn = pend_keys.size();
		for (int64_t i = 0; i < pn; i++) {
			int64_t pk = variant_to_int_or(pend_keys[i], -1);
			if (pk >= 0 && pk < r) {
				nack_pending.erase(pend_keys[i]);
				nack_expired[pk] = now_msec;
			}
		}
		Array self_entry;
		self_entry.resize(3);
		self_entry[0] = msg;
		self_entry[1] = length;
		self_entry[2] = usec;
		given.append(self_entry);
		Array res;
		res.resize(10);
		res[0] = 0;
		res[1] = given;
		res[2] = Array();
		res[3] = int64_t(0);
		res[4] = reorder_since;
		res[5] = 0;
		res[6] = 1;
		res[7] = 0;
		res[8] = 1;
		res[9] = seq_ready ? 0 : 1;
		return res;
	}
	bool hit = nack_pending.erase(r);
	int64_t top = std::max<int64_t>(reorder_high, expected_r - 1);
	Array missing;
	int32_t d_gaps = 0;
	if (r > top + 1 && (r - top - 1) <= (int64_t)MAX_NACK_GAP) {
		for (int64_t m = top + 1; m < r; m++) {
			if (!nack_pending.has(m) && !reorder.has(m)) {
				nack_pending[m] = now_msec;
				missing.append(m);
			}
		}
		if (!missing.is_empty()) {
			d_gaps = 1;
		}
	}
	int64_t next_since = reorder.is_empty() ? now_msec : reorder_since;
	Array entry;
	entry.resize(3);
	entry[0] = msg;
	entry[1] = length;
	entry[2] = usec;
	reorder[r] = entry;
	int64_t next_high = std::max<int64_t>(reorder_high, r);
	Array res;
	res.resize(10);
	res[0] = 1;
	res[1] = Array();
	res[2] = missing;
	res[3] = next_high;
	res[4] = next_since;
	res[5] = hit ? 1 : 0;
	res[6] = d_gaps;
	res[7] = 0;
	res[8] = 0;
	res[9] = -1;
	return res;
}

Array WorldBridgeHotNative::reorder_flush_step(int64_t now_msec, int64_t expected_r, Dictionary reorder,
		Dictionary nack_pending, Dictionary nack_expired, Dictionary reorder_gap_ok) const {
	return flush_reorder_internal(now_msec, expected_r, reorder, nack_pending, nack_expired, reorder_gap_ok);
}

Array WorldBridgeHotNative::check_nack_timeouts_step(int64_t now_msec, int32_t reorder_max_msec,
		int32_t reorder_max, int32_t nack_timeout_msec, int32_t nack_grace_msec,
		const Dictionary &reorder, int64_t reorder_since,
		Dictionary nack_pending, Dictionary nack_expired) const {
	// Returns [give_up_first: bool, timed_out_count: int, give_up_after: bool]
	Array res;
	res.resize(3);
	bool give_up_first = !reorder.is_empty() && ((now_msec - reorder_since > (int64_t)reorder_max_msec) || (reorder.size() > (int64_t)reorder_max));
	if (!nack_expired.is_empty()) {
		Array exp_keys = nack_expired.keys();
		std::vector<Variant> stale;
		int64_t en = exp_keys.size();
		for (int64_t i = 0; i < en; i++) {
			int64_t exp_at = variant_to_int_or(nack_expired[exp_keys[i]], 0);
			if (now_msec - exp_at > (int64_t)nack_grace_msec) {
				stale.push_back(exp_keys[i]);
			}
		}
		for (const Variant &k : stale) {
			nack_expired.erase(k);
		}
	}
	int32_t timed_out = 0;
	if (!nack_pending.is_empty()) {
		Array pend_keys = nack_pending.keys();
		std::vector<Variant> expired;
		int64_t pn = pend_keys.size();
		for (int64_t i = 0; i < pn; i++) {
			int64_t sent_at = variant_to_int_or(nack_pending[pend_keys[i]], 0);
			if (now_msec - sent_at > (int64_t)nack_timeout_msec) {
				expired.push_back(pend_keys[i]);
			}
		}
		for (const Variant &k : expired) {
			int64_t ik = variant_to_int_or(k, -1);
			nack_pending.erase(k);
			nack_expired[ik] = now_msec;
			timed_out++;
		}
	}
	bool give_up_after = (timed_out > 0) && !reorder.is_empty();
	res[0] = give_up_first;
	res[1] = timed_out;
	res[2] = give_up_after;
	return res;
}

Array WorldBridgeHotNative::coalesce_compact_fast(const Array &queue, bool world_ready, bool coalesce_updates) const {
	Array res;
	int64_t n = queue.size();
	if (!coalesce_updates || !world_ready || n <= 1) {
		res.append(queue);
		res.append(int32_t(0));
		return res;
	}
	int64_t single_last[3] = { -1, -1, -1 };
	struct MultiTick {
		int64_t parts = 1;
		uint64_t mask = 0;
		std::unordered_set<int64_t> extra_parts;
		bool complete() const {
			if (parts <= 1) {
				return true;
			}
			if (parts <= 64 && extra_parts.empty()) {
				int64_t cnt = 0;
				uint64_t m = mask;
				while (m) {
					m &= (m - 1);
					cnt++;
				}
				return cnt >= parts;
			}
			int64_t cnt = (int64_t)extra_parts.size();
			uint64_t m = mask;
			while (m) {
				m &= (m - 1);
				cnt++;
			}
			return cnt >= parts;
		}
		void add_part(int64_t part) {
			if (part >= 1 && part <= 64) {
				mask |= (1ULL << (uint64_t)(part - 1));
			} else {
				extra_parts.insert(part);
			}
		}
	};
	std::unordered_map<int64_t, MultiTick> multi_ticks[5];
	std::vector<int8_t> entry_kind((size_t)n, -1);
	std::vector<int64_t> entry_tick((size_t)n, -1);
	char buf[32];

	for (int64_t i = 0; i < n; i++) {
		Variant item = queue[i];
		if (item.get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary d = item;
		if (d.has("r")) {
			continue;
		}
		int len = 0;
		if (!extract_ascii_str(d.get("t", Variant()), buf, sizeof(buf), len)) {
			continue;
		}
		int sid = single_snap_id(buf, len);
		if (sid >= 0) {
			single_last[sid] = i;
			entry_kind[(size_t)i] = (int8_t)sid;
			continue;
		}
		int mid = multi_snap_id(buf, len);
		if (mid >= 0) {
			int64_t k = variant_to_int_or(d.get("k", Variant()), -1);
			if (k < 0) {
				continue;
			}
			int64_t part = variant_to_int_or(d.get("part", Variant(1)), 1);
			int64_t parts = std::max<int64_t>(1, variant_to_int_or(d.get("parts", Variant(1)), 1));
			MultiTick &mt = multi_ticks[mid][k];
			if (parts > mt.parts) {
				mt.parts = parts;
			}
			mt.add_part(part);
			entry_kind[(size_t)i] = (int8_t)(10 + mid);
			entry_tick[(size_t)i] = k;
		}
	}

	int64_t multi_best[5] = { -1, -1, -1, -1, -1 };
	for (int m = 0; m < 5; m++) {
		for (const auto &kv : multi_ticks[m]) {
			if (kv.second.complete() && kv.first > multi_best[m]) {
				multi_best[m] = kv.first;
			}
		}
	}

	bool any_candidate = (single_last[0] >= 0 || single_last[1] >= 0 || single_last[2] >= 0 ||
			multi_best[0] >= 0 || multi_best[1] >= 0 || multi_best[2] >= 0 || multi_best[3] >= 0 || multi_best[4] >= 0);
	if (!any_candidate) {
		res.append(queue);
		res.append(int32_t(0));
		return res;
	}

	Array kept;
	int32_t coalesced = 0;
	for (int64_t i = 0; i < n; i++) {
		int8_t ek = entry_kind[(size_t)i];
		bool skip = false;
		if (ek >= 0 && ek < 3) {
			if (single_last[ek] >= 0 && i < single_last[ek]) {
				skip = true;
			}
		} else if (ek >= 10 && ek < 15) {
			int64_t bk = multi_best[ek - 10];
			if (bk >= 0 && entry_tick[(size_t)i] >= 0 && entry_tick[(size_t)i] < bk) {
				skip = true;
			}
		}
		if (skip) {
			coalesced++;
		} else {
			kept.append(queue[i]);
		}
	}
	res.append(kept);
	res.append(coalesced);
	return res;
}

int32_t WorldBridgeHotNative::drop_stale_range(Array waiting, int32_t from_idx, int32_t stale_until) const {
	int64_t wn = waiting.size();
	int64_t start = std::max<int64_t>(0, (int64_t)from_idx);
	int64_t end = std::min<int64_t>(wn, (int64_t)stale_until);
	if (start >= end) {
		return 0;
	}
	for (int64_t i = start; i < end; i++) {
		waiting[i] = Variant();
	}
	return (int32_t)(end - start);
}

// --- main.gd: Per-frame message/entity delta batch routing & frame math ---

static int64_t classify_main_dict(const Dictionary &msg, int32_t world_surface_idx) {
	char t[32];
	int len = 0;
	if (!extract_ascii_str(msg.get("t", Variant()), t, sizeof(t), len)) {
		return WorldBridgeHotNative::MAIN_ROUTE_OTHER;
	}
	int64_t route = WorldBridgeHotNative::MAIN_ROUTE_OTHER;
	int64_t flags = 0;

	// Fast length-switched dispatch: MAIN_FLAG_FX for every type fx.gd handles, a route for main.gd's match branches
	// (client/tests/message_router_test.gd sends every type through it).
	switch (len) {
		case 2: {
			if (t[0] == 'm' && t[1] == 'e') {
				route = WorldBridgeHotNative::MAIN_ROUTE_ME;
			} else if (t[0] == 'm' && t[1] == 'v') {
				route = WorldBridgeHotNative::MAIN_ROUTE_MV;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (t[0] == 'r' && t[1] == 'b') {
				route = WorldBridgeHotNative::MAIN_ROUTE_RB;
			} else if (t[0] == 'b' && t[1] == 's') {
				route = WorldBridgeHotNative::MAIN_ROUTE_BS;
			} else if (t[0] == 'b' && t[1] == 'i') {
				route = WorldBridgeHotNative::MAIN_ROUTE_BI;
			} else if (t[0] == 'i' && t[1] == 'h') {
				route = WorldBridgeHotNative::MAIN_ROUTE_IH;
			} else if (t[0] == 'i' && t[1] == 'e') {
				route = WorldBridgeHotNative::MAIN_ROUTE_IE;
			} else if (t[0] == 'g' && t[1] == 'i') {
				route = WorldBridgeHotNative::MAIN_ROUTE_GI;
			} else if (t[0] == 'h' && t[1] == 'p') {
				route = WorldBridgeHotNative::MAIN_ROUTE_HP;
			} else if (t[0] == 't' && t[1] == 'f') {
				route = WorldBridgeHotNative::MAIN_ROUTE_TF;
			} else if (t[0] == 't' && t[1] == 's') {
				route = WorldBridgeHotNative::MAIN_ROUTE_TS;
			} else if (t[0] == 't' && t[1] == 'r') {
				route = WorldBridgeHotNative::MAIN_ROUTE_TR;
			} else if (t[0] == 'p' && t[1] == 'j') {
				route = WorldBridgeHotNative::MAIN_ROUTE_PJ;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (t[0] == 'g' && t[1] == 'f') {
				route = WorldBridgeHotNative::MAIN_ROUTE_NOOP;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (t[0] == 'e' && t[1] == 'n') {
				route = WorldBridgeHotNative::MAIN_ROUTE_EN;
			} else if ((t[0] == 'f' && t[1] == 'l') || (t[0] == 'p' && t[1] == 'w') || (t[0] == 'h' && t[1] == 't')) {
				route = WorldBridgeHotNative::MAIN_ROUTE_FL_PW_HT;
			} else if (t[0] == 'l' && t[1] == 't') {
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			}
			break;
		}
		case 3: {
			if (eq_lit(t, 3, "hsw", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_HSW;
			} else if (eq_lit(t, 3, "dec", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_DEC;
			} else if (eq_lit(t, 3, "mnd", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_MND;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
				int64_t g = variant_to_int_or(msg.get("g", Variant(0)), 0);
				int64_t gi = variant_to_int_or(msg.get("gi", Variant(0)), 0);
				if (g == 1 && gi != 1) {
					flags |= WorldBridgeHotNative::MAIN_FLAG_MND_BELT;
				}
			} else if (eq_lit(t, 3, "pku", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_PKU;
			} else if (eq_lit(t, 3, "cov", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_COV;
			} else if (eq_lit(t, 3, "pol", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_POL;
			} else if (eq_lit(t, 3, "lod", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_LOD;
				flags |= WorldBridgeHotNative::MAIN_FLAG_IS_LOD_EXACT;
				if (msg.has("pol")) {
					flags |= WorldBridgeHotNative::MAIN_FLAG_HAS_POL;
				}
			} else if (eq_lit(t, 3, "sky", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_SKY;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (eq_lit(t, 3, "inv", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_INV;
			} else if (eq_lit(t, 3, "gui", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_GUI;
			} else if (eq_lit(t, 3, "msg", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_MSG;
				if (msg.has("tech")) {
					flags |= WorldBridgeHotNative::MAIN_FLAG_HAS_TECH;
				} else {
					if (msg.has("rf") && variant_to_int_or(msg["rf"], 0) != 0) {
						flags |= WorldBridgeHotNative::MAIN_FLAG_HAS_RF;
					}
					if (msg.has("s")) {
						flags |= WorldBridgeHotNative::MAIN_FLAG_HAS_S;
					}
				}
			} else if (eq_lit(t, 3, "add", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_ADD;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (eq_lit(t, 3, "upd", 3)) {
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (eq_lit(t, 3, "del", 3)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_DEL;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (eq_lit(t, 3, "afx", 3) || eq_lit(t, 3, "atk", 3)) {
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			}
			break;
		}
		case 4: {
			if (eq_lit(t, 4, "bfar", 4)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_BFAR;
			} else if (eq_lit(t, 4, "iuse", 4)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_IUSE;
			} else if (eq_lit(t, 4, "acol", 4)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_ACOL;
			} else if (eq_lit(t, 4, "shot", 4)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_NOOP;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (eq_lit(t, 4, "died", 4)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_DIED;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (eq_lit(t, 4, "guns", 4)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_GUNS;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (eq_lit(t, 4, "pols", 4)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_POLS;
			} else if (eq_lit(t, 4, "lodm", 4) || eq_lit(t, 4, "lodr", 4)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_LOD;
			} else if (eq_lit(t, 4, "plat", 4)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_PLAT;
				if (msg.has("k")) {
					flags |= WorldBridgeHotNative::MAIN_FLAG_HAS_K;
				}
			} else if (eq_lit(t, 4, "vsnd", 4) || eq_lit(t, 4, "esnd", 4)) {
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			}
			break;
		}
		case 5: {
			if (eq_lit(t, 5, "raise", 5)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_RAISE;
			} else if (eq_lit(t, 5, "steps", 5) || eq_lit(t, 5, "tiles", 5)) {
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			}
			break;
		}
		case 6: {
			if (eq_lit(t, 6, "eprops", 6)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_EPROPS;
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			} else if (eq_lit(t, 6, "ui_sfx", 6)) {
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			}
			break;
		}
		case 7: {
			if (eq_lit(t, 7, "dprotos", 7)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_DPROTOS;
			} else if (eq_lit(t, 7, "surface", 7)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_SURFACE;
			} else if (eq_lit(t, 7, "recipes", 7)) {
				route = WorldBridgeHotNative::MAIN_ROUTE_RECIPES;
			} else if (eq_lit(t, 7, "welcome", 7)) {
				flags |= WorldBridgeHotNative::MAIN_FLAG_FX;
			}
			break;
		}
		default:
			break;
	}

	if (route == WorldBridgeHotNative::MAIN_ROUTE_COV ||
			route == WorldBridgeHotNative::MAIN_ROUTE_POL ||
			route == WorldBridgeHotNative::MAIN_ROUTE_POLS ||
			route == WorldBridgeHotNative::MAIN_ROUTE_LOD) {
		int64_t si = variant_to_int_or(msg.get("si", Variant(-1)), -1);
		if (world_surface_idx < 0 || si == (int64_t)world_surface_idx) {
			flags |= WorldBridgeHotNative::MAIN_FLAG_SI_MATCH;
		}
	}

	return route | flags;
}

int64_t WorldBridgeHotNative::classify_main_message(const Dictionary &msg, int32_t world_surface_idx) const {
	return classify_main_dict(msg, world_surface_idx);
}

PackedInt64Array WorldBridgeHotNative::classify_main_batch(const Array &msgs, int32_t world_surface_idx) const {
	int64_t n = msgs.size();
	PackedInt64Array out;
	if (n <= 0) {
		return out;
	}
	out.resize(n);
	int64_t *dst = out.ptrw();
	for (int64_t i = 0; i < n; i++) {
		Variant v = msgs[i];
		if (v.get_type() == Variant::DICTIONARY) {
			dst[i] = classify_main_dict(v, world_surface_idx);
		} else {
			dst[i] = MAIN_ROUTE_NONE;
		}
	}
	return out;
}

PackedInt32Array WorldBridgeHotNative::extract_belt_change(const Dictionary &msg, bool is_del) const {
	PackedInt32Array out;
	if (is_del) {
		out.resize(5);
		int32_t *dst = out.ptrw();
		dst[0] = 1;
		dst[1] = (int32_t)variant_to_int_or(msg.get("u", Variant(0)), 0);
		dst[2] = (int32_t)variant_to_int_or(msg.get("p", Variant(0)), 0);
		dst[3] = (int32_t)variant_to_int_or(msg.get("x", Variant(0)), 0);
		dst[4] = (int32_t)variant_to_int_or(msg.get("y", Variant(0)), 0);
		return out;
	}
	Variant ev = msg.get("e", Variant());
	if (ev.get_type() != Variant::ARRAY) {
		out.resize(1);
		out.set(0, 0);
		return out;
	}
	Array e = ev;
	if (e.size() < 5) {
		out.resize(1);
		out.set(0, 0);
		return out;
	}
	if (e.size() > 5 && e[5].get_type() == Variant::DICTIONARY) {
		Dictionary ex = e[5];
		if (ex.has("gh")) {
			out.resize(1);
			out.set(0, 0);
			return out;
		}
	}
	out.resize(4);
	int32_t *dst = out.ptrw();
	dst[0] = 2;
	dst[1] = (int32_t)variant_to_int_or(e[1], 0);
	dst[2] = (int32_t)variant_to_int_or(e[2], 0);
	dst[3] = (int32_t)variant_to_int_or(e[3], 0);
	return out;
}

Array WorldBridgeHotNative::ups_window_step(double now_sec, double newest_tick,
		const PackedFloat64Array &times_in, const PackedFloat64Array &ticks_in) const {
	Array out;
	PackedFloat64Array times_out;
	PackedFloat64Array ticks_out;
	if (!std::isfinite(now_sec) || !std::isfinite(newest_tick)) {
		out.append(-1.0);
		out.append(times_in);
		out.append(ticks_in);
		return out;
	}
	int64_t n = std::min<int64_t>(times_in.size(), ticks_in.size());
	const double *tptr = n > 0 ? times_in.ptr() : nullptr;
	const double *kptr = n > 0 ? ticks_in.ptr() : nullptr;
	int64_t drop = 0;
	while ((n + 1 - drop) > 2 && drop < n && (now_sec - tptr[drop] > 2.0)) {
		drop++;
	}
	int64_t keep = n - drop;
	times_out.resize(keep + 1);
	ticks_out.resize(keep + 1);
	double *tdst = times_out.ptrw();
	double *kdst = ticks_out.ptrw();
	if (keep > 0) {
		std::memcpy(tdst, tptr + drop, (size_t)keep * sizeof(double));
		std::memcpy(kdst, kptr + drop, (size_t)keep * sizeof(double));
	}
	tdst[keep] = now_sec;
	kdst[keep] = newest_tick;
	double ups = -1.0;
	if (keep >= 1) {
		double span = tdst[keep] - tdst[0];
		if (std::isfinite(span) && span >= 1.0) {
			double raw = (kdst[keep] - kdst[0]) / span;
			if (std::isfinite(raw)) {
				ups = std::min(60.0, raw);
			}
		}
	}
	out.append(ups);
	out.append(times_out);
	out.append(ticks_out);
	return out;
}

Vector3 WorldBridgeHotNative::sky_step(double daytime, double darkness, double sky_daytime, double sky_darkness,
		double delta, bool has_forced, double forced_daytime, double forced_darkness) const {
	if (!std::isfinite(daytime) || !std::isfinite(darkness) ||
			!std::isfinite(sky_daytime) || !std::isfinite(sky_darkness) || !std::isfinite(delta)) {
		return Vector3(0.15f, 0.0f, 0.0f);
	}
	double blend = std::min(1.0, std::max(0.0, delta) * 2.0);
	double next_day = daytime + wrapf_d(sky_daytime - daytime, -0.5, 0.5) * blend;
	next_day = next_day - std::floor(next_day);
	double next_dark = darkness + (sky_darkness - darkness) * blend;
	if (has_forced && std::isfinite(forced_daytime) && std::isfinite(forced_darkness)) {
		next_day = forced_daytime;
		next_dark = forced_darkness;
	}
	double night = std::clamp(next_dark / 0.85, 0.0, 1.0);
	return Vector3((real_t)next_day, (real_t)next_dark, (real_t)night);
}

Array WorldBridgeHotNative::planet_pose_calc(double u) const {
	Array out;
	if (!std::isfinite(u)) {
		out.append(0.0);
		out.append(Vector3(0.0f, -1.0f, 0.0f));
		out.append(0.0);
		return out;
	}
	double a = std::abs(u);
	double radius = std::asin(std::clamp(std::sin(PLANET_RADIUS_D) / std::pow(PLANET_FAR_D, a), -1.0, 1.0));
	double tilt = (u > 0.0)
			? (PLANET_TILT_BEHIND_D * std::pow(a, 1.5))
			: ((PLANET_RADIUS_D + (PLANET_EDGE_AHEAD_D - PLANET_RADIUS_D) * a) - radius);
	double north = (u <= 0.0) ? -1.0 : 1.0;
	double alpha = 1.0 - smoothstep_d(0.85, 1.0, a);
	out.append(radius);
	out.append(Vector3(0.0f, (real_t)(-std::cos(tilt)), (real_t)(north * std::sin(tilt))));
	out.append(alpha);
	return out;
}

int32_t WorldBridgeHotNative::compute_view_half_radius(const Rect2 &vr_rect) const {
	double sx = (double)vr_rect.size.x;
	double sy = (double)vr_rect.size.y;
	if (!std::isfinite(sx) || !std::isfinite(sy) || sx <= 0.0) {
		return 0;
	}
	int32_t raw = (int32_t)std::ceil(std::max(sx, sy) * 0.5) + 4;
	return std::clamp<int32_t>(raw, 16, 96);
}

Vector2 WorldBridgeHotNative::compute_ortho_view_tan(double fov_deg, const Vector2 &vp_size, bool keep_width) const {
	double sx = (double)vp_size.x;
	double sy = (double)vp_size.y;
	if (!std::isfinite(fov_deg) || !std::isfinite(sx) || !std::isfinite(sy)) {
		return Vector2(1.0f, 1.0f);
	}
	double clamped_fov = std::clamp(fov_deg, 1.0, 179.0);
	double t = std::tan(clamped_fov * (TAU_D / 360.0) * 0.5);
	if (keep_width) {
		return Vector2((real_t)t, (real_t)(t * sy / std::max(sx, 1.0)));
	}
	return Vector2((real_t)(t * sx / std::max(sy, 1.0)), (real_t)t);
}

static inline uint64_t pack_lod_chunk_key(int32_t cx, int32_t cy) {
	return (uint64_t(uint32_t(cx)) << 32) | uint64_t(uint32_t(cy));
}

static inline double lod_allowed_at_chunk(int32_t cx, int32_t cy, const Vector3 &cam, double per_tile,
		double flat, int32_t chunk_size, double lod_height) {
	if (flat >= 0.0) {
		return flat;
	}
	const double sz = double(chunk_size);
	const double x0 = double(cx) * sz;
	const double z0 = double(cy) * sz;
	const double dx = std::max(std::max(x0 - double(cam.x), double(cam.x) - (x0 + sz)), 0.0);
	const double dz = std::max(std::max(z0 - double(cam.z), double(cam.z) - (z0 + sz)), 0.0);
	const double dy = (double(cam.y) > 0.0) ? std::max(double(cam.y) - lod_height, 0.0) : -double(cam.y);
	return std::sqrt(dx * dx + dy * dy + dz * dz) * per_tile;
}

static inline bool lod_chunk_guarded(int32_t cx, int32_t cy, const Vector2 &focus, double radius_sq, int32_t chunk_size) {
	const double sz = double(chunk_size);
	const double x0 = double(cx) * sz;
	const double z0 = double(cy) * sz;
	const double dx = std::max(std::max(x0 - double(focus.x), double(focus.x) - (x0 + sz)), 0.0);
	const double dz = std::max(std::max(z0 - double(focus.y), double(focus.y) - (z0 + sz)), 0.0);
	return (dx * dx + dz * dz) <= radius_sq;
}

void WorldBridgeHotNative::lod_clear_chunks() {
	lod_chunks_.clear();
	pending_safe_allowed_.clear();
}

void WorldBridgeHotNative::lod_commit_safe_allowed(int32_t stop_cand) {
	for (const PendingSafeAllowed &p : pending_safe_allowed_) {
		if (stop_cand >= 0 && p.cand_idx >= stop_cand) {
			break;
		}
		auto it = lod_chunks_.find(p.key);
		if (it != lod_chunks_.end()) {
			it->second.lod_allowed = p.allowed;
			it->second.allowed_diverged = true;
		}
	}
	pending_safe_allowed_.clear();
}

double WorldBridgeHotNative::lod_sync_diverged_allowed(int32_t cx, int32_t cy) {
	auto it = lod_chunks_.find(pack_lod_chunk_key(cx, cy));
	if (it == lod_chunks_.end() || !it->second.allowed_diverged) {
		return -1.0;
	}
	it->second.allowed_diverged = false;
	return it->second.lod_allowed;
}

void WorldBridgeHotNative::lod_erase_chunk(int32_t cx, int32_t cy) {
	lod_chunks_.erase(pack_lod_chunk_key(cx, cy));
}

void WorldBridgeHotNative::lod_set_chunk_visible(int32_t cx, int32_t cy, bool visible) {
	auto it = lod_chunks_.find(pack_lod_chunk_key(cx, cy));
	if (it != lod_chunks_.end()) {
		it->second.visible = visible;
	}
}

void WorldBridgeHotNative::lod_upsert_chunk(int32_t cx, int32_t cy, bool visible, bool has_lods, bool lod_partial,
		bool has_fades, int32_t lod_gen, double lod_allowed, double safe_min, double safe_max,
		const Vector4 &safe_sig) {
	LodChunkEntry &e = lod_chunks_[pack_lod_chunk_key(cx, cy)];
	e.visible = visible;
	e.has_lods = has_lods;
	e.lod_partial = lod_partial;
	e.has_fades = has_fades;
	e.allowed_diverged = false;
	e.lod_gen = lod_gen;
	e.lod_allowed = lod_allowed;
	e.safe_min = safe_min;
	e.safe_max = safe_max;
	e.safe_sig = safe_sig;
}

Array WorldBridgeHotNative::select_lod_updates(const PackedInt32Array &coords, const Vector3 &at, double per_tile,
		double flat, const PackedVector3Array &ahead_points, bool zoom_guard_on,
		const Vector2 &guard_focus, const Vector3 &guard_at, double guard_per_tile,
		double guard_flat, double guard_radius, int32_t level_gen, const Vector4 &lod_sig,
		double look_again, int32_t chunk_size, double lod_height, bool cut_rest_active,
		const Dictionary &cut_view) {
	PackedInt32Array selected_indices;
	PackedVector3Array selected_at;
	PackedInt32Array selected_flags;
	PackedInt32Array selected_looked_before;
	PackedInt32Array ahead_coords;
	PackedInt32Array ahead_indices;
	int32_t looked_total = 0;
	pending_safe_allowed_.clear();

	const int64_t nc = coords.size() / 2;
	const int32_t *cptr = coords.ptr();
	const int64_t na = ahead_points.size();
	const Vector3 *aptr = ahead_points.ptr();
	const double guard_r_sq = guard_radius * guard_radius;
	const bool check_cut_view = cut_rest_active && !cut_view.is_empty();

	for (int64_t i = 0; i < nc; i++) {
		const int32_t cx = cptr[i * 2];
		const int32_t cy = cptr[i * 2 + 1];
		auto it = lod_chunks_.find(pack_lod_chunk_key(cx, cy));
		if (it == lod_chunks_.end()) {
			continue;
		}
		LodChunkEntry &e = it->second;
		Vector3 eff_at = at;
		bool ahead = false;
		if (na > 0) {
			const Vector3 lo(real_t(cx * chunk_size), 0.0f, real_t(cy * chunk_size));
			const Vector3 hi(real_t((cx + 1) * chunk_size), real_t(lod_height), real_t((cy + 1) * chunk_size));
			real_t best_d = at.distance_squared_to(at.clamp(lo, hi));
			for (int64_t j = 0; j < na; j++) {
				const Vector3 &p = aptr[j];
				const real_t d = p.distance_squared_to(p.clamp(lo, hi));
				if (d < best_d) {
					best_d = d;
					eff_at = p;
				}
			}
			ahead = (eff_at != at);
		}
		if (!e.visible && !ahead) {
			continue;
		}
		if (ahead) {
			ahead_coords.push_back(cx);
			ahead_coords.push_back(cy);
			ahead_indices.push_back((int32_t)i);
		}
		const int32_t looked_before = looked_total;
		looked_total += 1;
		if (!e.has_lods) {
			continue;
		}
		double allowed = lod_allowed_at_chunk(cx, cy, eff_at, per_tile, flat, chunk_size, lod_height);
		if (zoom_guard_on && lod_chunk_guarded(cx, cy, guard_focus, guard_r_sq, chunk_size)) {
			allowed = std::min(allowed, lod_allowed_at_chunk(cx, cy, guard_at, guard_per_tile, guard_flat, chunk_size, lod_height));
		}
		if (!e.has_fades && !e.lod_partial && e.lod_gen == level_gen) {
			if (e.lod_allowed > 0.0 && std::abs(allowed - e.lod_allowed) <= e.lod_allowed * look_again) {
				continue;
			}
			if (e.safe_sig == lod_sig && e.safe_max > e.safe_min) {
				const bool above_min = (e.safe_min <= 0.0) ? (allowed >= 0.0) : (allowed > e.safe_min * (1.0 + 1e-6) + 1e-9);
				const bool below_max = (!std::isfinite(e.safe_max)) ? true : (allowed < e.safe_max * (1.0 - 1e-6) - 1e-9);
				if (above_min && below_max) {
					const double next_allowed = std::max(allowed, 1e-6);
					if (selected_indices.is_empty()) {
						e.lod_allowed = next_allowed;
						e.allowed_diverged = true;
					} else {
						pending_safe_allowed_.push_back({ pack_lod_chunk_key(cx, cy), (int32_t)i, next_allowed });
					}
					continue;
				}
			}
		}
		int32_t flags = 0;
		if (ahead && !e.visible) {
			flags |= 1;
		}
		if (cut_rest_active && (!check_cut_view || !cut_view.has(Vector2i(cx, cy)))) {
			flags |= 2;
		}
		if (e.allowed_diverged) {
			flags |= 4;
		}
		selected_indices.push_back((int32_t)i);
		selected_at.push_back(eff_at);
		selected_flags.push_back(flags);
		selected_looked_before.push_back(looked_before);
	}

	Array out;
	out.resize(7);
	out[0] = selected_indices;
	out[1] = selected_at;
	out[2] = selected_flags;
	out[3] = selected_looked_before;
	out[4] = looked_total;
	out[5] = ahead_coords;
	out[6] = ahead_indices;
	return out;
}

void WorldBridgeHotNative::_bind_methods() {
	// world.gd: Shadow hull & row-run culling
	ClassDB::bind_method(D_METHOD("hull_row", "hull", "y0", "y1"), &WorldBridgeHotNative::hull_row);
	ClassDB::bind_method(D_METHOD("rect_meets_hull", "rect", "hull"), &WorldBridgeHotNative::rect_meets_hull);
	ClassDB::bind_method(D_METHOD("hull_chunk_runs", "hull", "row_ys", "chunk_size"), &WorldBridgeHotNative::hull_chunk_runs);
	ClassDB::bind_method(D_METHOD("shadow_run_diffs", "hull", "row_ys", "prev_runs", "chunk_size"), &WorldBridgeHotNative::shadow_run_diffs);
	ClassDB::bind_method(D_METHOD("expand_shadow_points", "pts", "pad", "up_sun"), &WorldBridgeHotNative::expand_shadow_points);

	// world.gd: Subscription ring diffing, row-runs & queue ranking
	ClassDB::bind_method(D_METHOD("sector_vector", "sector", "sectors"), &WorldBridgeHotNative::sector_vector, DEFVAL(8));
	ClassDB::bind_method(D_METHOD("distance_along", "d", "f", "behind"), &WorldBridgeHotNative::distance_along, DEFVAL(3));
	ClassDB::bind_method(D_METHOD("distance_along_lead", "d", "f", "lead", "behind"), &WorldBridgeHotNative::distance_along_lead, DEFVAL(3));
	ClassDB::bind_method(D_METHOD("chunk_build_rank", "d", "f", "lead", "is_hidden", "behind"), &WorldBridgeHotNative::chunk_build_rank, DEFVAL(3));
	ClassDB::bind_method(D_METHOD("compute_lookahead_lead", "vel", "radius", "walk_mode", "prev_active"), &WorldBridgeHotNative::compute_lookahead_lead);
	ClassDB::bind_method(D_METHOD("compute_sector_bias", "vel", "lookahead_on", "walk_mode", "prev_active", "moving_speed"),
			&WorldBridgeHotNative::compute_sector_bias, DEFVAL(3.0));
	ClassDB::bind_method(D_METHOD("square_rows", "center", "radius", "list"), &WorldBridgeHotNative::square_rows);
	ClassDB::bind_method(D_METHOD("square_rows_from_rows", "center", "radius", "row_grid"), &WorldBridgeHotNative::square_rows_from_rows);
	ClassDB::bind_method(D_METHOD("sub_ring_diff_and_shift", "old_center", "new_center", "radius", "row_grid"), &WorldBridgeHotNative::sub_ring_diff_and_shift);
	ClassDB::bind_method(D_METHOD("sub_pick_from_order", "ord_flat", "row_grid", "center", "radius", "cursor", "lim", "max_pick"), &WorldBridgeHotNative::sub_pick_from_order);
	ClassDB::bind_method(D_METHOD("prio_order_packed", "radius", "sector", "lead", "sectors", "behind", "walk_mode"), &WorldBridgeHotNative::prio_order_packed, DEFVAL(8), DEFVAL(3), DEFVAL(true));
	ClassDB::bind_method(D_METHOD("rank_order_chunks", "cs", "center", "wanted_f", "live_a", "live_b", "hidden_map", "live_on", "behind", "lead"),
			&WorldBridgeHotNative::rank_order_chunks, DEFVAL(3), DEFVAL(Vector2i(0, 0)));
	ClassDB::bind_method(D_METHOD("select_warm_evictions", "warm", "sq_center", "sq_radius", "max_rings", "limit", "hidden_maps", "chunks_map", "shrink_low_mem"),
			&WorldBridgeHotNative::select_warm_evictions, DEFVAL(Variant()), DEFVAL(false));

	// world.gd: LOD band sweeps, priority scoring & hydration index math
	ClassDB::bind_method(D_METHOD("lod_motion_speed", "at", "prev", "p", "prev_p", "delta", "zoom_ref"), &WorldBridgeHotNative::lod_motion_speed, DEFVAL(32.0));
	ClassDB::bind_method(D_METHOD("lod_ring_offset", "r", "pos"), &WorldBridgeHotNative::lod_ring_offset);
	ClassDB::bind_method(D_METHOD("lod_ring_offsets", "r", "start_pos", "count"), &WorldBridgeHotNative::lod_ring_offsets);
	ClassDB::bind_method(D_METHOD("lod_due_bands", "band_buf", "at", "p", "ortho", "gen", "now_msec", "high", "reach", "chunk_size", "gen_msec", "look_again"),
			&WorldBridgeHotNative::lod_due_bands, DEFVAL(32), DEFVAL(250), DEFVAL(0.03));
	ClassDB::bind_method(D_METHOD("lod_clear_chunks"), &WorldBridgeHotNative::lod_clear_chunks);
	ClassDB::bind_method(D_METHOD("lod_erase_chunk", "cx", "cy"), &WorldBridgeHotNative::lod_erase_chunk);
	ClassDB::bind_method(D_METHOD("lod_set_chunk_visible", "cx", "cy", "visible"), &WorldBridgeHotNative::lod_set_chunk_visible);
	ClassDB::bind_method(D_METHOD("lod_upsert_chunk", "cx", "cy", "visible", "has_lods", "lod_partial", "has_fades",
			"lod_gen", "lod_allowed", "safe_min", "safe_max", "safe_sig"), &WorldBridgeHotNative::lod_upsert_chunk);
	ClassDB::bind_method(D_METHOD("lod_chunk_count"), &WorldBridgeHotNative::lod_chunk_count);
	ClassDB::bind_method(D_METHOD("select_lod_updates", "coords", "at", "per_tile", "flat", "ahead_points",
			"zoom_guard_on", "guard_focus", "guard_at", "guard_per_tile", "guard_flat", "guard_radius",
			"level_gen", "lod_sig", "look_again", "chunk_size", "lod_height", "cut_rest_active", "cut_view"),
			&WorldBridgeHotNative::select_lod_updates);
	ClassDB::bind_method(D_METHOD("lod_commit_safe_allowed", "stop_cand"), &WorldBridgeHotNative::lod_commit_safe_allowed);
	ClassDB::bind_method(D_METHOD("lod_sync_diverged_allowed", "cx", "cy"), &WorldBridgeHotNative::lod_sync_diverged_allowed);
	ClassDB::bind_method(D_METHOD("compute_xi_cursors", "xi", "xe_size", "n", "slice_size"), &WorldBridgeHotNative::compute_xi_cursors);
	ClassDB::bind_method(D_METHOD("hydrate_step_plan", "step", "num_msgs", "num_deltas", "num_decs", "ri", "ents_count", "slice_size", "is_sliced"), &WorldBridgeHotNative::hydrate_step_plan);
	ClassDB::bind_method(D_METHOD("prioritize_states", "st_lists", "st_at", "st_i", "center", "entities", "near_rings"), &WorldBridgeHotNative::prioritize_states, DEFVAL(2));

	// bridge.gd: Reorder window, NACK list packing & batch coalescing
	ClassDB::bind_method(D_METHOD("check_reliable_seq_step", "msg", "t", "now_msec", "expected_r",
			"seq_connected", "seq_world_ready", "world_ready", "prio_barriers", "nack_enabled",
			"resync_guard", "max_gap", "nack_grace_msec", "nack_pending", "nack_expired", "reorder_gap_ok"),
			&WorldBridgeHotNative::check_reliable_seq_step);
	ClassDB::bind_method(D_METHOD("reorder_step", "msg", "t", "length", "usec", "now_msec", "expected_r",
			"seq_connected", "seq_world_ready", "world_ready", "prio_barriers", "nack_enabled",
			"reliable_reorder", "max_gap", "reorder_max", "reorder", "reorder_high", "reorder_since",
			"nack_pending", "nack_expired", "reorder_gap_ok"),
			&WorldBridgeHotNative::reorder_step);
	ClassDB::bind_method(D_METHOD("reorder_flush_step", "now_msec", "expected_r", "reorder", "nack_pending", "nack_expired", "reorder_gap_ok"),
			&WorldBridgeHotNative::reorder_flush_step);
	ClassDB::bind_method(D_METHOD("check_nack_timeouts_step", "now_msec", "reorder_max_msec", "reorder_max",
			"nack_timeout_msec", "nack_grace_msec", "reorder", "reorder_since", "nack_pending", "nack_expired"),
			&WorldBridgeHotNative::check_nack_timeouts_step);
	ClassDB::bind_method(D_METHOD("coalesce_compact_fast", "queue", "world_ready", "coalesce_updates"), &WorldBridgeHotNative::coalesce_compact_fast);
	ClassDB::bind_method(D_METHOD("drop_stale_range", "waiting", "from_idx", "stale_until"), &WorldBridgeHotNative::drop_stale_range);

	// main.gd: Per-frame message/entity delta batch routing & frame math
	ClassDB::bind_method(D_METHOD("classify_main_message", "msg", "world_surface_idx"), &WorldBridgeHotNative::classify_main_message, DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("classify_main_batch", "msgs", "world_surface_idx"), &WorldBridgeHotNative::classify_main_batch, DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("extract_belt_change", "msg", "is_del"), &WorldBridgeHotNative::extract_belt_change);
	ClassDB::bind_method(D_METHOD("ups_window_step", "now_sec", "newest_tick", "times_in", "ticks_in"), &WorldBridgeHotNative::ups_window_step);
	ClassDB::bind_method(D_METHOD("sky_step", "daytime", "darkness", "sky_daytime", "sky_darkness", "delta", "has_forced", "forced_daytime", "forced_darkness"),
			&WorldBridgeHotNative::sky_step);
	ClassDB::bind_method(D_METHOD("planet_pose_calc", "u"), &WorldBridgeHotNative::planet_pose_calc);
	ClassDB::bind_method(D_METHOD("compute_view_half_radius", "vr_rect"), &WorldBridgeHotNative::compute_view_half_radius);
	ClassDB::bind_method(D_METHOD("compute_ortho_view_tan", "fov_deg", "vp_size", "keep_width"), &WorldBridgeHotNative::compute_ortho_view_tan);
}
