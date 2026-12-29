// SPDX-License-Identifier: GPL-3.0-or-later
#include "highlight_native.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <unordered_set>
#include <utility>
#include <vector>

namespace godot {

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kTau = 6.28318530717958647692;
constexpr double kFar = 1.0e9;
constexpr float kFarStep = 1.0e9f;
constexpr int kHillMaxCells = 32;
constexpr int kMaxTrapezoidSubdiv = 64;

struct RectF {
	float x0;
	float y0;
	float x1;
	float y1;
};

struct SpanF {
	float x0;
	float x1;
};

struct OpenSpan {
	float x0;
	float x1;
	int out_idx;
};

static Array pack_mesh_arrays(const std::vector<Vector3> &p_verts, const std::vector<Color> &p_cols) {
	if (p_verts.empty()) {
		return Array();
	}
	PackedVector3Array v_arr;
	PackedColorArray c_arr;
	const int64_t n = static_cast<int64_t>(p_verts.size());
	v_arr.resize(n);
	c_arr.resize(n);
	std::memcpy(v_arr.ptrw(), p_verts.data(), static_cast<size_t>(n) * sizeof(Vector3));
	std::memcpy(c_arr.ptrw(), p_cols.data(), static_cast<size_t>(n) * sizeof(Color));
	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = v_arr;
	arrays[Mesh::ARRAY_COLOR] = c_arr;
	return arrays;
}

struct PendingAreaRect {
	Rect2 r;
	Color color;
};

static bool area_rect_grid(const Rect2 &p_r, bool p_hills_on, float p_tile_step, int &r_nx, int &r_ny,
		int p_max_cells = kHillMaxCells, bool p_clamp_base = true) {
	if (p_r.size.x <= 0.0f || p_r.size.y <= 0.0f) {
		return false;
	}
	int nx = 1;
	int ny = 1;
	if (p_hills_on && p_max_cells > 1) {
		const float base = p_clamp_base ? std::clamp(p_tile_step, 1.0f, 2.0f) : std::max(p_tile_step, 1.0f);
		const float step = std::max(base, std::max(p_r.size.x, p_r.size.y) / static_cast<float>(p_max_cells));
		nx = std::clamp(static_cast<int>(std::ceil(p_r.size.x / step)), 1, p_max_cells);
		ny = std::clamp(static_cast<int>(std::ceil(p_r.size.y / step)), 1, p_max_cells);
	}
	r_nx = nx;
	r_ny = ny;
	return true;
}

static size_t count_area_rect_verts(const Rect2 &p_r, bool p_hills_on, float p_tile_step,
		int p_max_cells = kHillMaxCells, bool p_clamp_base = true) {
	int nx = 1;
	int ny = 1;
	if (!area_rect_grid(p_r, p_hills_on, p_tile_step, nx, ny, p_max_cells, p_clamp_base)) {
		return 0u;
	}
	return static_cast<size_t>(nx) * static_cast<size_t>(ny) * 6u;
}

static void emit_area_rect(const Rect2 &p_r, const Color &p_color, float p_lift, bool p_hills_on, float p_tile_step,
		Vector3 *&p_v_out, Color *&p_c_out, int p_max_cells = kHillMaxCells, bool p_clamp_base = true) {
	int nx = 1;
	int ny = 1;
	if (!area_rect_grid(p_r, p_hills_on, p_tile_step, nx, ny, p_max_cells, p_clamp_base)) {
		return;
	}
	const float rx = p_r.position.x;
	const float ry = p_r.position.y;
	const float ex = rx + p_r.size.x;
	const float ey = ry + p_r.size.y;
	const float dx = p_r.size.x / static_cast<float>(nx);
	const float dy = p_r.size.y / static_cast<float>(ny);

	Vector3 *v = p_v_out;
	Color *col = p_c_out;
	for (int iy = 0; iy < ny; ++iy) {
		const float y0 = ry + dy * static_cast<float>(iy);
		const float y1 = (iy == ny - 1) ? ey : (ry + dy * static_cast<float>(iy + 1));
		for (int ix = 0; ix < nx; ++ix) {
			const float x0 = rx + dx * static_cast<float>(ix);
			const float x1 = (ix == nx - 1) ? ex : (rx + dx * static_cast<float>(ix + 1));
			const Vector3 a(x0, p_lift, y0);
			const Vector3 b(x1, p_lift, y0);
			const Vector3 c(x1, p_lift, y1);
			const Vector3 d(x0, p_lift, y1);
			v[0] = a;
			v[1] = b;
			v[2] = c;
			v[3] = a;
			v[4] = c;
			v[5] = d;
			col[0] = p_color;
			col[1] = p_color;
			col[2] = p_color;
			col[3] = p_color;
			col[4] = p_color;
			col[5] = p_color;
			v += 6;
			col += 6;
		}
	}
	p_v_out = v;
	p_c_out = col;
}

struct RingSpec {
	double cx;
	double cy;
	double big;
	double small;
	double turn;
	double d0x;
	double d0y;
	double d1x;
	double d1y;
};

struct End3 {
	double x0;
	double xm;
	double x1;
};

struct RowSpan {
	End3 l;
	End3 r;
};

static inline End3 min3(const End3 &a, const End3 &b) {
	return {std::min(a.x0, b.x0), std::min(a.xm, b.xm), std::min(a.x1, b.x1)};
}

static inline End3 max3(const End3 &a, const End3 &b) {
	return {std::max(a.x0, b.x0), std::max(a.xm, b.xm), std::max(a.x1, b.x1)};
}

static inline double chord_x(double cx, double cy, double r, double y, double side) {
	const double d = y - cy;
	return cx + side * std::sqrt(std::max(r * r - d * d, 0.0));
}

static bool half_plane(double cx, double cy, double ux, double uy, double s,
		double y0, double ym, double y1, RowSpan &out_span) {
	const double dy = ym - cy;
	constexpr End3 lo{-kFar, -kFar, -kFar};
	constexpr End3 hi{kFar, kFar, kFar};
	if (std::abs(uy) < 1e-6) {
		if (ux * dy * s >= 0.0) {
			out_span = {lo, hi};
			return true;
		}
		return false;
	}
	const End3 edge{
		cx + ux * (y0 - cy) / uy,
		cx + ux * dy / uy,
		cx + ux * (y1 - cy) / uy
	};
	if (-uy * s > 0.0) {
		out_span = {edge, hi};
	} else {
		out_span = {lo, edge};
	}
	return true;
}

static bool cut_span(const RowSpan &a, const RowSpan &b, RowSpan &out_span) {
	const End3 l = max3(a.l, b.l);
	const End3 r = min3(a.r, b.r);
	if (l.xm < r.xm) {
		out_span = {l, r};
		return true;
	}
	return false;
}

static void emit_trapezoid(std::vector<Vector2> &out_pts, const End3 &l, const End3 &r, double y0, double y1) {
	double lt = l.x0;
	double rt = r.x0;
	if (lt > rt) {
		lt = (lt + rt) * 0.5;
		rt = lt;
	}
	double lb = l.x1;
	double rb = r.x1;
	if (lb > rb) {
		lb = (lb + rb) * 0.5;
		rb = lb;
	}
	out_pts.emplace_back(static_cast<float>(lt), static_cast<float>(y0));
	out_pts.emplace_back(static_cast<float>(rt), static_cast<float>(y0));
	out_pts.emplace_back(static_cast<float>(rb), static_cast<float>(y1));
	out_pts.emplace_back(static_cast<float>(lb), static_cast<float>(y1));
}

constexpr int kPipeStepsX[4] = {0, 1, 0, -1};
constexpr int kPipeStepsY[4] = {-1, 0, 1, 0};
constexpr float kPipeLift = 0.05f;
constexpr float kPipeJointHalf = 0.75f * 0.5f;
constexpr float kPipeUnderHalf = 1.0f * 0.5f;

static inline int64_t pack_i32_pair(int32_t p_x, int32_t p_y) {
	return (static_cast<int64_t>(p_x) << 32) | static_cast<uint32_t>(p_y);
}

static inline int32_t floor_div32(int32_t p_v) {
	return (p_v >= 0) ? (p_v >> 5) : -(((-p_v) + 31) >> 5);
}

static inline int32_t posmod_i(int32_t p_a, int32_t p_m) {
	const int32_t r = p_a % p_m;
	return (r < 0) ? (r + p_m) : r;
}

static inline Vector2 turn_dir_vec(const Vector2 &p_v, int32_t p_dir) {
	const double ang = static_cast<double>(p_dir) / 16.0 * kTau;
	const double c = std::cos(ang);
	const double s = std::sin(ang);
	return Vector2(static_cast<float>(p_v.x * c - p_v.y * s), static_cast<float>(p_v.x * s + p_v.y * c));
}

static inline Vector2 dir_unit_vec(int32_t p_dir) {
	const double ang = static_cast<double>(p_dir) / 16.0 * kTau;
	return Vector2(static_cast<float>(std::sin(ang)), static_cast<float>(-std::cos(ang)));
}

static inline int32_t step_index(int32_t p_dx, int32_t p_dy) {
	for (int32_t i = 0; i < 4; ++i) {
		if (kPipeStepsX[i] == p_dx && kPipeStepsY[i] == p_dy) {
			return i;
		}
	}
	return -1;
}

static Rect2 box_rect_for(const Vector2 &p_min, const Vector2 &p_max, const Vector2 &p_pos, int32_t p_dir) {
	Vector2 a = p_min;
	Vector2 b = p_max;
	switch (posmod_i(static_cast<int32_t>(std::round(static_cast<double>(p_dir) / 4.0)), 4)) {
		case 1:
			a = Vector2(-p_max.y, p_min.x);
			b = Vector2(-p_min.y, p_max.x);
			break;
		case 2:
			a = -p_max;
			b = -p_min;
			break;
		case 3:
			a = Vector2(p_min.y, -p_max.x);
			b = Vector2(p_max.y, -p_min.x);
			break;
		default:
			break;
	}
	return Rect2(p_pos + a, b - a);
}

static void emit_pipe_quad(const Vector2 &p_center, const Vector2 &p_axis, float p_half, float p_lift,
		std::vector<Vector3> &r_verts, std::vector<Vector2> &r_uvs, std::vector<int32_t> &r_idx) {
	const Vector2 a = (p_axis.length_squared() > 0.0f) ? p_axis.normalized() : Vector2(0.0f, -1.0f);
	const Vector2 r(-a.y, a.x);
	const Vector2 corners[4] = {
		p_center + a * p_half - r * p_half,
		p_center + a * p_half + r * p_half,
		p_center - a * p_half + r * p_half,
		p_center - a * p_half - r * p_half
	};
	const int32_t base = static_cast<int32_t>(r_verts.size());
	for (int i = 0; i < 4; ++i) {
		r_verts.emplace_back(corners[i].x, p_lift, corners[i].y);
		r_uvs.emplace_back((i == 1 || i == 2) ? 1.0f : 0.0f, (i >= 2) ? 1.0f : 0.0f);
	}
	r_idx.push_back(base);
	r_idx.push_back(base + 1);
	r_idx.push_back(base + 2);
	r_idx.push_back(base);
	r_idx.push_back(base + 2);
	r_idx.push_back(base + 3);
}

static void pack_quad_arrays(const std::vector<Vector3> &p_verts, const std::vector<Vector2> &p_uvs,
		const std::vector<int32_t> &p_idx, PackedVector3Array &r_v, PackedVector2Array &r_uv, PackedInt32Array &r_i) {
	if (p_verts.empty()) {
		return;
	}
	const int64_t vn = static_cast<int64_t>(p_verts.size());
	const int64_t in = static_cast<int64_t>(p_idx.size());
	r_v.resize(vn);
	r_uv.resize(vn);
	r_i.resize(in);
	std::memcpy(r_v.ptrw(), p_verts.data(), static_cast<size_t>(vn) * sizeof(Vector3));
	std::memcpy(r_uv.ptrw(), p_uvs.data(), static_cast<size_t>(vn) * sizeof(Vector2));
	std::memcpy(r_i.ptrw(), p_idx.data(), static_cast<size_t>(in) * sizeof(int32_t));
}

static inline float norm_zero(float p_v) {
	return (p_v == 0.0f) ? 0.0f : p_v;
}

static Array to_rect2_array(const std::vector<RectF> &p_rects) {
	Array out;
	out.resize(static_cast<int64_t>(p_rects.size()));
	for (size_t i = 0; i < p_rects.size(); ++i) {
		const RectF &r = p_rects[i];
		out[static_cast<int64_t>(i)] = Rect2(r.x0, r.y0, r.x1 - r.x0, r.y1 - r.y0);
	}
	return out;
}

static std::vector<RectF> union_rects_vec(const std::vector<RectF> &p_in) {
	if (p_in.empty()) {
		return {};
	}
	std::vector<RectF> rects;
	rects.reserve(p_in.size());
	std::vector<float> ys;
	ys.reserve(p_in.size() * 2u);
	for (const RectF &r : p_in) {
		if (r.x1 <= r.x0 || r.y1 <= r.y0) {
			continue;
		}
		const float x0 = norm_zero(r.x0);
		const float y0 = norm_zero(r.y0);
		const float x1 = norm_zero(r.x1);
		const float y1 = norm_zero(r.y1);
		rects.push_back({x0, y0, x1, y1});
		ys.push_back(y0);
		ys.push_back(y1);
	}
	if (rects.empty()) {
		return {};
	}

	std::sort(ys.begin(), ys.end());
	ys.erase(std::unique(ys.begin(), ys.end()), ys.end());
	if (ys.size() < 2) {
		return {};
	}

	std::stable_sort(rects.begin(), rects.end(), [](const RectF &a, const RectF &b) {
		return a.y0 < b.y0;
	});

	std::vector<RectF> out_rects;
	out_rects.reserve(rects.size() * 2u);
	std::vector<RectF> active;
	std::vector<RectF> still;
	std::vector<SpanF> spans;
	std::vector<SpanF> merged;
	std::vector<OpenSpan> open;
	std::vector<OpenSpan> next_open;

	size_t next_idx = 0;
	for (size_t i = 0; i + 1 < ys.size(); ++i) {
		const float y0 = ys[i];
		const float y1 = ys[i + 1];

		while (next_idx < rects.size() && rects[next_idx].y0 <= y0) {
			active.push_back(rects[next_idx]);
			++next_idx;
		}

		still.clear();
		spans.clear();
		for (const RectF &r : active) {
			if (r.y1 > y0) {
				still.push_back(r);
				spans.push_back({r.x0, r.x1});
			}
		}
		active.swap(still);

		std::sort(spans.begin(), spans.end(), [](const SpanF &a, const SpanF &b) {
			return a.x0 < b.x0;
		});
		merged.clear();
		for (const SpanF &s : spans) {
			if (!merged.empty() && s.x0 <= merged.back().x1) {
				merged.back().x1 = std::max(merged.back().x1, s.x1);
			} else {
				merged.push_back(s);
			}
		}

		next_open.clear();
		size_t oi = 0;
		for (const SpanF &s : merged) {
			while (oi < open.size() && (open[oi].x0 < s.x0 || (open[oi].x0 == s.x0 && open[oi].x1 < s.x1))) {
				++oi;
			}
			if (oi < open.size() && open[oi].x0 == s.x0 && open[oi].x1 == s.x1) {
				const int k = open[oi].out_idx;
				out_rects[k].y1 = y1;
				next_open.push_back({s.x0, s.x1, k});
				++oi;
			} else {
				const int k = static_cast<int>(out_rects.size());
				out_rects.push_back({s.x0, y0, s.x1, y1});
				next_open.push_back({s.x0, s.x1, k});
			}
		}
		open.swap(next_open);
	}
	return out_rects;
}

static void merge_spans_vec(std::vector<SpanF> &r_spans, std::vector<SpanF> &r_out) {
	std::sort(r_spans.begin(), r_spans.end(), [](const SpanF &a, const SpanF &b) {
		return a.x0 < b.x0;
	});
	r_out.clear();
	for (const SpanF &s : r_spans) {
		if (!r_out.empty() && s.x0 <= r_out.back().x1) {
			r_out.back().x1 = std::max(r_out.back().x1, s.x1);
		} else {
			r_out.push_back(s);
		}
	}
}

static void subtract_rect_from_list(const RectF &p_r, const std::vector<RectF> &p_cuts, std::vector<RectF> &r_out) {
	if (p_r.x1 <= p_r.x0 || p_r.y1 <= p_r.y0) {
		return;
	}
	std::vector<RectF> clipped;
	clipped.reserve(p_cuts.size());
	std::vector<float> ys;
	ys.reserve(p_cuts.size() * 2u + 2u);
	ys.push_back(norm_zero(p_r.y0));
	ys.push_back(norm_zero(p_r.y1));

	for (const RectF &c : p_cuts) {
		const float ix0 = std::max(p_r.x0, c.x0);
		const float iy0 = std::max(p_r.y0, c.y0);
		const float ix1 = std::min(p_r.x1, c.x1);
		const float iy1 = std::min(p_r.y1, c.y1);
		if (ix1 > ix0 && iy1 > iy0) {
			const float ny0 = norm_zero(iy0);
			const float ny1 = norm_zero(iy1);
			clipped.push_back({norm_zero(ix0), ny0, norm_zero(ix1), ny1});
			ys.push_back(ny0);
			ys.push_back(ny1);
		}
	}
	if (clipped.empty()) {
		r_out.push_back(p_r);
		return;
	}

	std::sort(ys.begin(), ys.end());
	ys.erase(std::unique(ys.begin(), ys.end()), ys.end());
	std::vector<SpanF> spans;
	std::vector<SpanF> merged;

	for (size_t i = 0; i + 1 < ys.size(); ++i) {
		const float y0 = ys[i];
		const float y1 = ys[i + 1];
		if (y1 <= y0) {
			continue;
		}
		spans.clear();
		for (const RectF &c : clipped) {
			if (c.y0 <= y0 && c.y1 >= y1) {
				spans.push_back({c.x0, c.x1});
			}
		}
		merge_spans_vec(spans, merged);
		float x = p_r.x0;
		for (const SpanF &s : merged) {
			if (s.x0 > x) {
				r_out.push_back({x, y0, s.x0, y1});
			}
			x = std::max(x, s.x1);
		}
		if (x < p_r.x1) {
			r_out.push_back({x, y0, p_r.x1, y1});
		}
	}
}

static std::vector<RectF> outline_rects_vec(const std::vector<RectF> &p_in, float p_w) {
	if (p_in.empty() || p_w <= 0.0f) {
		return {};
	}
	std::vector<RectF> squares;
	squares.reserve(p_in.size());
	for (const RectF &r : p_in) {
		if (r.x1 > r.x0 && r.y1 > r.y0) {
			squares.push_back({norm_zero(r.x0), norm_zero(r.y0), norm_zero(r.x1), norm_zero(r.y1)});
		}
	}
	if (squares.empty()) {
		return {};
	}
	std::sort(squares.begin(), squares.end(), [](const RectF &a, const RectF &b) {
		if (a.x0 != b.x0) return a.x0 < b.x0;
		if (a.y0 != b.y0) return a.y0 < b.y0;
		if (a.x1 != b.x1) return a.x1 < b.x1;
		return a.y1 < b.y1;
	});
	squares.erase(std::unique(squares.begin(), squares.end(), [](const RectF &a, const RectF &b) {
		return a.x0 == b.x0 && a.y0 == b.y0 && a.x1 == b.x1 && a.y1 == b.y1;
	}), squares.end());

	const size_t n = squares.size();
	std::vector<float> prefix_max_x1(n);
	float run_max = squares[0].x1;
	for (size_t i = 0; i < n; ++i) {
		run_max = std::max(run_max, squares[i].x1);
		prefix_max_x1[i] = run_max;
	}

	std::vector<RectF> strips;
	strips.reserve(n * 4u);
	std::vector<RectF> nbrs;
	std::vector<SpanF> spans;
	std::vector<SpanF> merged;
	std::vector<RectF> cuts;

	for (size_t i = 0; i < n; ++i) {
		const RectF &a = squares[i];
		const float bw = std::min(p_w, std::min(a.x1 - a.x0, a.y1 - a.y0) * 0.5f);
		if (bw <= 0.0f) {
			continue;
		}
		const RectF near{a.x0 - bw, a.y0 - bw, a.x1 + bw, a.y1 + bw};
		const auto hi_it = std::upper_bound(squares.begin(), squares.end(), near.x1,
				[](float val, const RectF &r) { return val < r.x0; });
		const size_t hi = static_cast<size_t>(hi_it - squares.begin());

		nbrs.clear();
		for (size_t j = hi; j > 0; --j) {
			const size_t idx = j - 1;
			if (prefix_max_x1[idx] < near.x0) {
				break;
			}
			if (idx == i) {
				continue;
			}
			const RectF &b = squares[idx];
			if (b.x0 <= near.x1 && b.x1 >= near.x0 && b.y0 <= near.y1 && b.y1 >= near.y0) {
				nbrs.push_back(b);
			}
		}

		const RectF edge_strips[4] = {
			{a.x0, a.y0, a.x1, a.y0 + bw},
			{a.x0, a.y1 - bw, a.x1, a.y1},
			{a.x0, a.y0, a.x0 + bw, a.y1},
			{a.x1 - bw, a.y0, a.x1, a.y1},
		};
		const int edge_axis[4] = {1, 1, 0, 0};
		const int edge_side[4] = {-1, 1, -1, 1};

		for (int e = 0; e < 4; ++e) {
			const RectF &strip = edge_strips[e];
			const int axis = edge_axis[e];
			const int side = edge_side[e];
			const float line = (axis == 1) ? ((side > 0) ? a.y1 : a.y0) : ((side > 0) ? a.x1 : a.x0);
			const float a0 = (axis == 1) ? a.x0 : a.y0;
			const float a1 = (axis == 1) ? a.x1 : a.y1;

			spans.clear();
			for (const RectF &b : nbrs) {
				if (axis == 1) {
					const bool past = (side < 0) ? (b.y0 < line && b.y1 >= line) : (b.y0 <= line && b.y1 > line);
					if (past) {
						spans.push_back({b.x0, b.x1});
					}
				} else {
					const bool past = (side < 0) ? (b.x0 < line && b.x1 >= line) : (b.x0 <= line && b.x1 > line);
					if (past) {
						spans.push_back({b.y0, b.y1});
					}
				}
			}
			if (spans.empty()) {
				strips.push_back(strip);
				continue;
			}
			merge_spans_vec(spans, merged);
			cuts.clear();
			for (const SpanF &s : merged) {
				const float s0 = (s.x0 > a0) ? (s.x0 + bw) : s.x0;
				const float s1 = (s.x1 < a1) ? (s.x1 - bw) : s.x1;
				if (s1 > s0) {
					if (axis == 1) {
						cuts.push_back({s0, strip.y0, s1, strip.y1});
					} else {
						cuts.push_back({strip.x0, s0, strip.x1, s1});
					}
				}
			}
			if (cuts.empty()) {
				strips.push_back(strip);
			} else {
				subtract_rect_from_list(strip, cuts, strips);
			}
		}
	}
	if (strips.empty()) {
		return {};
	}
	return union_rects_vec(strips);
}

} // namespace

Array HighlightNative::union_rects(const Array &p_rects) const {
	const int64_t n = p_rects.size();
	if (n == 0) {
		return Array();
	}
	std::vector<RectF> rects;
	rects.reserve(static_cast<size_t>(n));
	for (int64_t i = 0; i < n; ++i) {
		const Variant &v = p_rects[i];
		if (v.get_type() != Variant::RECT2) {
			continue;
		}
		const Rect2 r = v;
		if (r.size.x > 0.0f && r.size.y > 0.0f) {
			rects.push_back({r.position.x, r.position.y, r.position.x + r.size.x, r.position.y + r.size.y});
		}
	}
	return to_rect2_array(union_rects_vec(rects));
}

Array HighlightNative::outline_rects(const Array &p_rects, float p_w) const {
	const int64_t n = p_rects.size();
	if (n == 0 || p_w <= 0.0f) {
		return Array();
	}
	std::vector<RectF> rects;
	rects.reserve(static_cast<size_t>(n));
	for (int64_t i = 0; i < n; ++i) {
		const Variant &v = p_rects[i];
		if (v.get_type() != Variant::RECT2) {
			continue;
		}
		const Rect2 r = v;
		if (r.size.x > 0.0f && r.size.y > 0.0f) {
			rects.push_back({r.position.x, r.position.y, r.position.x + r.size.x, r.position.y + r.size.y});
		}
	}
	return to_rect2_array(outline_rects_vec(rects, p_w));
}

Dictionary HighlightNative::roboport_coverage(const PackedVector2Array &p_positions, const PackedFloat32Array &p_lrs,
		const PackedFloat32Array &p_crs, bool p_edge, float p_edge_w) const {
	Dictionary out;
	const int64_t n = std::min(p_positions.size(), std::min(p_lrs.size(), p_crs.size()));
	std::vector<RectF> log_rects;
	std::vector<RectF> con_rects;
	log_rects.reserve(static_cast<size_t>(n));
	con_rects.reserve(static_cast<size_t>(n));

	const Vector2 *pos_ptr = p_positions.ptr();
	const float *lr_ptr = p_lrs.ptr();
	const float *cr_ptr = p_crs.ptr();
	for (int64_t i = 0; i < n; ++i) {
		const Vector2 &p = pos_ptr[i];
		const float lr = lr_ptr[i];
		const float cr = cr_ptr[i];
		if (lr > 0.0f) {
			log_rects.push_back({p.x - lr, p.y - lr, p.x + lr, p.y + lr});
		}
		if (cr > 0.0f) {
			con_rects.push_back({p.x - cr, p.y - cr, p.x + cr, p.y + cr});
		}
	}

	const std::vector<RectF> log_union = union_rects_vec(log_rects);
	const std::vector<RectF> con_union = union_rects_vec(con_rects);
	std::vector<RectF> con_only;
	if (!con_union.empty()) {
		if (log_union.empty()) {
			con_only = con_union;
		} else {
			std::vector<RectF> log_sorted = log_union;
			std::sort(log_sorted.begin(), log_sorted.end(), [](const RectF &a, const RectF &b) {
				return a.x0 < b.x0;
			});
			std::vector<float> log_prefix_max_x1(log_sorted.size());
			float run_max = log_sorted[0].x1;
			for (size_t i = 0; i < log_sorted.size(); ++i) {
				run_max = std::max(run_max, log_sorted[i].x1);
				log_prefix_max_x1[i] = run_max;
			}
			std::vector<RectF> local_cuts;
			for (const RectF &r : con_union) {
				const auto hi_it = std::lower_bound(log_sorted.begin(), log_sorted.end(), r.x1,
						[](const RectF &b, float val) { return b.x0 < val; });
				const size_t hi = static_cast<size_t>(hi_it - log_sorted.begin());
				local_cuts.clear();
				for (size_t j = hi; j > 0; --j) {
					const size_t idx = j - 1;
					if (log_prefix_max_x1[idx] <= r.x0) {
						break;
					}
					const RectF &b = log_sorted[idx];
					if (b.x0 < r.x1 && b.x1 > r.x0 && b.y0 < r.y1 && b.y1 > r.y0) {
						local_cuts.push_back(b);
					}
				}
				subtract_rect_from_list(r, local_cuts, con_only);
			}
		}
	}

	out["con_only"] = to_rect2_array(con_only);
	out["log_union"] = to_rect2_array(log_union);
	if (p_edge) {
		out["con_edge"] = to_rect2_array(outline_rects_vec(con_rects, p_edge_w));
		out["log_edge"] = to_rect2_array(outline_rects_vec(log_rects, p_edge_w));
	} else {
		out["con_edge"] = Array();
		out["log_edge"] = Array();
	}
	return out;
}

Dictionary HighlightNative::roboport_network(const PackedVector2Array &p_all_pos, const PackedFloat32Array &p_all_lr,
		const PackedFloat32Array &p_all_cr, const PackedInt32Array &p_all_units,
		int64_t p_start_unit, const Vector2 &p_start_pos, float p_start_lr, float p_start_cr,
		float p_default_cr, const PackedVector2Array &p_from_game) const {
	struct PortEntry {
		Vector2 pos;
		float lr;
		float cr;
		int32_t unit;
	};

	const int64_t n = std::min(std::min(p_all_pos.size(), p_all_lr.size()),
			std::min(p_all_cr.size(), p_all_units.size()));
	std::vector<PortEntry> all;
	all.reserve(static_cast<size_t>(n));
	float max_lr = std::max(0.0f, p_start_lr);
	float hovered_cr = p_start_cr;

	const Vector2 *pos_ptr = p_all_pos.ptr();
	const float *lr_ptr = p_all_lr.ptr();
	const float *cr_ptr = p_all_cr.ptr();
	const int32_t *unit_ptr = p_all_units.ptr();

	for (int64_t i = 0; i < n; ++i) {
		const PortEntry pe{pos_ptr[i], lr_ptr[i], cr_ptr[i], unit_ptr[i]};
		all.push_back(pe);
		max_lr = std::max(max_lr, pe.lr);
		if (hovered_cr < 0.0f && ((p_start_unit > 0 && pe.unit == p_start_unit) || pe.pos.distance_squared_to(p_start_pos) < 0.01f)) {
			hovered_cr = pe.cr;
		}
	}
	if (hovered_cr < 0.0f) {
		hovered_cr = p_default_cr;
	}

	std::sort(all.begin(), all.end(), [](const PortEntry &a, const PortEntry &b) {
		return a.pos.x < b.pos.x;
	});

	std::vector<PortEntry> ports;
	ports.reserve(std::min<size_t>(all.size() + 1u, 64u));
	ports.push_back({p_start_pos, p_start_lr, hovered_cr, static_cast<int32_t>(p_start_unit)});

	std::vector<int32_t> visited_idx(all.size(), -1);
	for (size_t i = 0; i < all.size(); ++i) {
		const PortEntry &a = all[i];
		if ((p_start_unit > 0 && a.unit == p_start_unit) || a.pos.distance_squared_to(p_start_pos) < 0.01f) {
			visited_idx[i] = 0;
			break;
		}
	}

	std::vector<int32_t> queue;
	queue.reserve(64u);
	queue.push_back(0);
	std::unordered_set<uint64_t> edges;
	std::vector<Vector2> line_pts;

	const int64_t fg_n = p_from_game.size();
	const Vector2 *fg_ptr = p_from_game.ptr();
	for (int64_t fi = 0; fi < fg_n; ++fi) {
		const Vector2 &gp = fg_ptr[fi];
		const auto lo_it = std::lower_bound(all.begin(), all.end(), gp.x - 0.5f,
				[](const PortEntry &p, float val) { return p.pos.x < val; });
		const auto hi_it = std::upper_bound(all.begin(), all.end(), gp.x + 0.5f,
				[](float val, const PortEntry &p) { return val < p.pos.x; });
		int64_t found = -1;
		for (auto it = lo_it; it != hi_it; ++it) {
			if (it->pos.distance_squared_to(gp) < 0.25f) {
				found = static_cast<int64_t>(it - all.begin());
				break;
			}
		}
		if (found >= 0) {
			const size_t fidx = static_cast<size_t>(found);
			int32_t idx;
			if (visited_idx[fidx] >= 0) {
				idx = visited_idx[fidx];
			} else {
				idx = static_cast<int32_t>(ports.size());
				visited_idx[fidx] = idx;
				ports.push_back(all[fidx]);
				queue.push_back(idx);
			}
			if (idx != 0) {
				const uint64_t ek = static_cast<uint64_t>(static_cast<uint32_t>(idx));
				if (edges.insert(ek).second) {
					line_pts.push_back(p_start_pos);
					line_pts.push_back(ports[static_cast<size_t>(idx)].pos);
				}
			}
		} else {
			line_pts.push_back(p_start_pos);
			line_pts.push_back(gp);
		}
	}

	size_t head = 0;
	while (head < queue.size()) {
		const int32_t cur_i = queue[head++];
		const PortEntry cur = ports[static_cast<size_t>(cur_i)];
		const float reach_x = cur.lr + max_lr;
		const auto lo_it = std::lower_bound(all.begin(), all.end(), cur.pos.x - reach_x,
				[](const PortEntry &p, float val) { return p.pos.x < val; });
		const auto hi_it = std::upper_bound(all.begin(), all.end(), cur.pos.x + reach_x,
				[](float val, const PortEntry &p) { return val < p.pos.x; });
		for (auto it = lo_it; it != hi_it; ++it) {
			const size_t j = static_cast<size_t>(it - all.begin());
			const PortEntry &other = *it;
			const float sum_lr = cur.lr + other.lr;
			if (std::abs(cur.pos.x - other.pos.x) > sum_lr || std::abs(cur.pos.y - other.pos.y) > sum_lr) {
				continue;
			}
			int32_t other_i;
			if (visited_idx[j] >= 0) {
				other_i = visited_idx[j];
			} else {
				other_i = static_cast<int32_t>(ports.size());
				visited_idx[j] = other_i;
				ports.push_back(other);
				queue.push_back(other_i);
			}
			if (other_i != cur_i) {
				const uint32_t lo_u = static_cast<uint32_t>(std::min(cur_i, other_i));
				const uint32_t hi_u = static_cast<uint32_t>(std::max(cur_i, other_i));
				const uint64_t ek = (static_cast<uint64_t>(lo_u) << 32) | hi_u;
				if (edges.insert(ek).second) {
					line_pts.push_back(cur.pos);
					line_pts.push_back(other.pos);
				}
			}
		}
	}

	const int64_t pn = static_cast<int64_t>(ports.size());
	PackedVector2Array out_pos;
	PackedFloat32Array out_lr;
	PackedFloat32Array out_cr;
	PackedInt32Array out_units;
	out_pos.resize(pn);
	out_lr.resize(pn);
	out_cr.resize(pn);
	out_units.resize(pn);
	Vector2 *op = out_pos.ptrw();
	float *olr = out_lr.ptrw();
	float *ocr = out_cr.ptrw();
	int32_t *ou = out_units.ptrw();
	for (int64_t i = 0; i < pn; ++i) {
		const PortEntry &pe = ports[static_cast<size_t>(i)];
		op[i] = pe.pos;
		olr[i] = pe.lr;
		ocr[i] = pe.cr;
		ou[i] = pe.unit;
	}

	const int64_t ln = static_cast<int64_t>(line_pts.size());
	PackedVector2Array out_lines;
	out_lines.resize(ln);
	if (ln > 0) {
		std::memcpy(out_lines.ptrw(), line_pts.data(), static_cast<size_t>(ln) * sizeof(Vector2));
	}

	Dictionary out;
	out["port_pos"] = out_pos;
	out["port_lr"] = out_lr;
	out["port_cr"] = out_cr;
	out["port_units"] = out_units;
	out["line_pts"] = out_lines;
	return out;
}

Array HighlightNative::build_area_mesh(const Array &p_area_marks, float p_lift, bool p_hills_on, float p_tile_step) const {
	return _build_area_mesh_impl(p_area_marks, p_lift, p_hills_on, p_tile_step, 0);
}

Array HighlightNative::build_area_mesh_capped(const Array &p_area_marks, float p_lift, bool p_hills_on, float p_tile_step,
		int64_t p_max_quads) const {
	return _build_area_mesh_impl(p_area_marks, p_lift, p_hills_on, p_tile_step, p_max_quads);
}

Array HighlightNative::_build_area_mesh_impl(const Array &p_area_marks, float p_lift, bool p_hills_on, float p_tile_step,
		int64_t p_max_quads) const {
	std::vector<PendingAreaRect> jobs;
	size_t total_verts = 0u;

	auto push_rect = [&](const Rect2 &p_r, const Color &p_c) {
		const size_t vc = count_area_rect_verts(p_r, p_hills_on, p_tile_step);
		if (vc > 0u) {
			jobs.push_back({p_r, p_c});
			total_verts += vc;
		}
	};

	const int64_t n = p_area_marks.size();
	jobs.reserve(static_cast<size_t>(n) * 4u);
	for (int64_t i = 0; i < n; ++i) {
		const Variant &mv = p_area_marks[i];
		if (mv.get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary m = mv;
		const String k = m.get("k", "");
		if (k == "area") {
			const Rect2 r = m.get("rect", Rect2());
			if (r.size.x <= 0.0f || r.size.y <= 0.0f) {
				continue;
			}
			const Color fill = m.get("fill", Color());
			const Color edge = m.get("edge", Color());
			push_rect(r, fill);
			const float w = std::clamp(r.size.x * 0.004f, 0.06f, 0.2f);
			const float bw = std::min(w, std::min(r.size.x, r.size.y) * 0.5f);
			if (bw > 0.0f) {
				push_rect(Rect2(r.position.x, r.position.y, r.size.x, bw), edge);
				push_rect(Rect2(r.position.x, r.position.y + r.size.y - bw, r.size.x, bw), edge);
				if (r.size.y > bw * 2.0f) {
					push_rect(Rect2(r.position.x, r.position.y + bw, bw, r.size.y - bw * 2.0f), edge);
					push_rect(Rect2(r.position.x + r.size.x - bw, r.position.y + bw, bw, r.size.y - bw * 2.0f), edge);
				}
			}
		} else if (k == "cover") {
			const Color col = m.get("c", Color());
			const Variant rv = m.get("rects", Array());
			if (rv.get_type() != Variant::ARRAY) {
				continue;
			}
			const Array rects = rv;
			const int64_t rn = rects.size();
			jobs.reserve(jobs.size() + static_cast<size_t>(rn));
			for (int64_t j = 0; j < rn; ++j) {
				const Variant &rcv = rects[j];
				if (rcv.get_type() != Variant::RECT2) {
					continue;
				}
				push_rect(rcv, col);
			}
		}
	}

	if (total_verts == 0u) {
		return Array();
	}

	float eff_step = p_tile_step;
	int eff_max_cells = kHillMaxCells;
	bool clamp_base = true;
	const size_t cap_verts = (p_max_quads > 0) ? (static_cast<size_t>(p_max_quads) * 6u) : 0u;
	if (p_hills_on && cap_verts > 0u && total_verts > cap_verts) {
		clamp_base = false;
		if (jobs.size() * 6u >= cap_verts) {
			eff_max_cells = 1;
			total_verts = jobs.size() * 6u;
		} else {
			const float base = std::clamp(p_tile_step, 1.0f, 2.0f);
			const double ratio = static_cast<double>(total_verts) / static_cast<double>(cap_verts);
			eff_step = std::max(base, static_cast<float>(base * std::sqrt(ratio)));
			for (int attempt = 0; attempt < 8; ++attempt) {
				size_t recount = 0u;
				for (const PendingAreaRect &job : jobs) {
					recount += count_area_rect_verts(job.r, true, eff_step, eff_max_cells, false);
				}
				total_verts = recount;
				if (total_verts <= cap_verts || eff_max_cells <= 1) {
					break;
				}
				eff_step *= 1.5f;
				eff_max_cells = std::max(1, eff_max_cells / 2);
			}
			if (total_verts > cap_verts) {
				eff_max_cells = 1;
				total_verts = jobs.size() * 6u;
			}
		}
	}

	PackedVector3Array v_arr;
	PackedColorArray c_arr;
	v_arr.resize(static_cast<int64_t>(total_verts));
	c_arr.resize(static_cast<int64_t>(total_verts));
	Vector3 *v_out = v_arr.ptrw();
	Color *c_out = c_arr.ptrw();
	for (const PendingAreaRect &job : jobs) {
		emit_area_rect(job.r, job.color, p_lift, p_hills_on, eff_step, v_out, c_out, eff_max_cells, clamp_base);
	}

	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = v_arr;
	arrays[Mesh::ARRAY_COLOR] = c_arr;
	return arrays;
}

PackedVector2Array HighlightNative::union_rows(const Array &p_list, float p_band_max) const {
	const int64_t n = p_list.size();
	if (n == 0) {
		return PackedVector2Array();
	}

	std::vector<RingSpec> rings;
	rings.reserve(static_cast<size_t>(n));
	double top = kFar;
	double bottom = -kFar;
	double r_max = 0.0;

	for (int64_t i = 0; i < n; ++i) {
		const Variant &rv = p_list[i];
		if (rv.get_type() != Variant::ARRAY) {
			continue;
		}
		const Array rg = rv;
		if (rg.size() < 5) {
			continue;
		}
		const Vector2 c = rg[0];
		const double big = static_cast<double>(rg[1]);
		const double small = static_cast<double>(rg[2]);
		const double turn = static_cast<double>(rg[3]);
		const int dir = static_cast<int>(rg[4]);

		RingSpec spec;
		spec.cx = static_cast<double>(c.x);
		spec.cy = static_cast<double>(c.y);
		spec.big = big;
		spec.small = small;
		spec.turn = turn;
		if (turn < 1.0) {
			const double ang = static_cast<double>(dir) / 16.0 * kTau;
			const double half = turn * kPi;
			spec.d0x = std::sin(ang - half);
			spec.d0y = -std::cos(ang - half);
			spec.d1x = std::sin(ang + half);
			spec.d1y = -std::cos(ang + half);
		} else {
			spec.d0x = 0.0;
			spec.d0y = 0.0;
			spec.d1x = 0.0;
			spec.d1y = 0.0;
		}
		rings.push_back(spec);

		top = std::min(top, spec.cy - big);
		bottom = std::max(bottom, spec.cy + big);
		r_max = std::max(r_max, big);
	}

	if (rings.empty() || top >= bottom - 0.0001) {
		return PackedVector2Array();
	}

	const double band = std::clamp(r_max / 96.0, 0.25, std::max(static_cast<double>(p_band_max), 0.25));
	std::vector<RowSpan> spans;
	spans.reserve(rings.size() * 2u);
	std::vector<Vector2> out_pts;
	out_pts.reserve(static_cast<size_t>((bottom - top) / band + 4.0) * 8u);

	double y0 = top;
	while (y0 < bottom - 0.0001) {
		const double y1 = std::min(y0 + band, bottom);
		const double ym = (y0 + y1) * 0.5;
		spans.clear();

		for (const RingSpec &rg : rings) {
			const double dy = ym - rg.cy;
			if (std::abs(dy) >= rg.big) {
				continue;
			}
			const RowSpan outer{
				{chord_x(rg.cx, rg.cy, rg.big, y0, -1.0), chord_x(rg.cx, rg.cy, rg.big, ym, -1.0), chord_x(rg.cx, rg.cy, rg.big, y1, -1.0)},
				{chord_x(rg.cx, rg.cy, rg.big, y0, 1.0), chord_x(rg.cx, rg.cy, rg.big, ym, 1.0), chord_x(rg.cx, rg.cy, rg.big, y1, 1.0)}
			};

			RowSpan parts[2];
			int part_count = 0;
			if (rg.small > 0.0 && std::abs(dy) < rg.small) {
				const End3 il{chord_x(rg.cx, rg.cy, rg.small, y0, -1.0), chord_x(rg.cx, rg.cy, rg.small, ym, -1.0), chord_x(rg.cx, rg.cy, rg.small, y1, -1.0)};
				const End3 ir{chord_x(rg.cx, rg.cy, rg.small, y0, 1.0), chord_x(rg.cx, rg.cy, rg.small, ym, 1.0), chord_x(rg.cx, rg.cy, rg.small, y1, 1.0)};
				parts[0] = {outer.l, il};
				parts[1] = {ir, outer.r};
				part_count = 2;
			} else {
				parts[0] = outer;
				part_count = 1;
			}

			if (rg.turn >= 1.0) {
				for (int pi = 0; pi < part_count; ++pi) {
					spans.push_back(parts[pi]);
				}
				continue;
			}

			RowSpan h1;
			RowSpan h2;
			const bool has_h1 = half_plane(rg.cx, rg.cy, rg.d0x, rg.d0y, 1.0, y0, ym, y1, h1);
			const bool has_h2 = half_plane(rg.cx, rg.cy, rg.d1x, rg.d1y, -1.0, y0, ym, y1, h2);
			RowSpan wedges[2];
			int wedge_count = 0;
			if (rg.turn <= 0.5) {
				RowSpan both;
				if (has_h1 && has_h2 && cut_span(h1, h2, both)) {
					wedges[wedge_count++] = both;
				}
			} else {
				if (has_h1) {
					wedges[wedge_count++] = h1;
				}
				if (has_h2) {
					wedges[wedge_count++] = h2;
				}
			}

			for (int pi = 0; pi < part_count; ++pi) {
				for (int wi = 0; wi < wedge_count; ++wi) {
					RowSpan s;
					if (cut_span(parts[pi], wedges[wi], s)) {
						spans.push_back(s);
					}
				}
			}
		}

		if (!spans.empty()) {
			std::sort(spans.begin(), spans.end(), [](const RowSpan &a, const RowSpan &b) {
				return a.l.xm < b.l.xm;
			});
			End3 left = spans[0].l;
			End3 right = spans[0].r;
			for (size_t i = 1; i < spans.size(); ++i) {
				const End3 &l = spans[i].l;
				const End3 &r = spans[i].r;
				if (l.xm <= right.xm || l.x0 < right.x0 - 0.0001 || l.x1 < right.x1 - 0.0001) {
					left = min3(left, l);
					right = max3(right, r);
				} else {
					emit_trapezoid(out_pts, left, right, y0, y1);
					left = l;
					right = r;
				}
			}
			emit_trapezoid(out_pts, left, right, y0, y1);
		}
		y0 = y1;
	}

	PackedVector2Array out;
	if (!out_pts.empty()) {
		out.resize(static_cast<int64_t>(out_pts.size()));
		std::memcpy(out.ptrw(), out_pts.data(), out_pts.size() * sizeof(Vector2));
	}
	return out;
}

Array HighlightNative::build_trapezoid_mesh(const PackedVector2Array &p_quads, float p_lift, float p_step, const Color &p_color) const {
	const int64_t qn = p_quads.size();
	if (qn < 4) {
		return Array();
	}
	const Vector2 *qptr = p_quads.ptr();
	const bool sub = p_step < kFarStep;

	int64_t total_quads = 0;
	for (int64_t i = 0; i + 3 < qn; i += 4) {
		if (!sub) {
			total_quads += 1;
		} else {
			const float w = std::max(qptr[i + 1].x - qptr[i].x, qptr[i + 2].x - qptr[i + 3].x);
			total_quads += std::clamp(static_cast<int>(std::ceil(w / p_step)), 1, kMaxTrapezoidSubdiv);
		}
	}
	if (total_quads == 0) {
		return Array();
	}

	std::vector<Vector3> verts;
	std::vector<Color> cols;
	verts.reserve(static_cast<size_t>(total_quads) * 6u);
	cols.reserve(static_cast<size_t>(total_quads) * 6u);

	for (int64_t i = 0; i + 3 < qn; i += 4) {
		const Vector2 &a = qptr[i];
		const Vector2 &b = qptr[i + 1];
		const Vector2 &c = qptr[i + 2];
		const Vector2 &d = qptr[i + 3];
		const int segs = sub
			? std::clamp(static_cast<int>(std::ceil(std::max(b.x - a.x, c.x - d.x) / p_step)), 1, kMaxTrapezoidSubdiv)
			: 1;
		for (int s = 0; s < segs; ++s) {
			const float t0 = static_cast<float>(s) / static_cast<float>(segs);
			const float t1 = static_cast<float>(s + 1) / static_cast<float>(segs);
			const Vector2 p0 = a.lerp(b, t0);
			const Vector2 p1 = a.lerp(b, t1);
			const Vector2 q1 = d.lerp(c, t1);
			const Vector2 q0 = d.lerp(c, t0);
			const Vector3 v0(p0.x, p_lift, p0.y);
			const Vector3 v1(p1.x, p_lift, p1.y);
			const Vector3 v2(q1.x, p_lift, q1.y);
			const Vector3 v3(q0.x, p_lift, q0.y);
			verts.push_back(v0);
			verts.push_back(v1);
			verts.push_back(v2);
			verts.push_back(v0);
			verts.push_back(v2);
			verts.push_back(v3);
			for (int k = 0; k < 6; ++k) {
				cols.push_back(p_color);
			}
		}
	}

	return pack_mesh_arrays(verts, cols);
}

Array HighlightNative::build_pipeline_quads(const PackedVector2Array &p_centers_axes, float p_half_size, float p_lift) const {
	const int64_t n_pairs = p_centers_axes.size() / 2;
	if (n_pairs <= 0) {
		return Array();
	}
	const Vector2 *ptr = p_centers_axes.ptr();
	std::vector<Vector3> verts;
	std::vector<Vector2> uvs;
	std::vector<int32_t> idx;
	verts.reserve(static_cast<size_t>(n_pairs) * 4u);
	uvs.reserve(static_cast<size_t>(n_pairs) * 4u);
	idx.reserve(static_cast<size_t>(n_pairs) * 6u);
	for (int64_t i = 0; i < n_pairs; ++i) {
		emit_pipe_quad(ptr[i * 2], ptr[i * 2 + 1], p_half_size, p_lift, verts, uvs, idx);
	}
	PackedVector3Array pv;
	PackedVector2Array puv;
	PackedInt32Array pi;
	pack_quad_arrays(verts, uvs, idx, pv, puv, pi);
	Array out;
	out.resize(3);
	out[0] = pv;
	out[1] = puv;
	out[2] = pi;
	return out;
}

HighlightNative::EntityKey HighlightNative::_make_key(const Variant &p_key) {
	EntityKey k;
	const Variant::Type t = p_key.get_type();
	if (t == Variant::INT) {
		k.is_num = true;
		k.num = static_cast<int64_t>(p_key);
	} else {
		k.is_num = false;
		k.str = String(p_key);
		k.str_hash = k.str.hash();
	}
	return k;
}

void HighlightNative::_sync_world_protos(WorldPipeCache &p_cache, Object *p_world) {
	if (p_world == nullptr) {
		return;
	}
	const Variant protos_var = p_world->get("protos");
	Object *protos_obj = Object::cast_to<Object>(protos_var);
	if (protos_obj == nullptr) {
		return;
	}
	const int64_t ver = static_cast<int64_t>(protos_obj->get("version"));
	if (ver == p_cache.protos_ver && !p_cache.protos.empty()) {
		return;
	}
	p_cache.protos_ver = ver;
	p_cache.protos.clear();
	p_cache.chunks.clear();
	const Variant ents_var = protos_obj->get("entities");
	if (ents_var.get_type() != Variant::DICTIONARY) {
		return;
	}
	const Dictionary ents = ents_var;
	const Array vals = ents.values();
	for (int64_t i = 0; i < vals.size(); ++i) {
		Object *ep = Object::cast_to<Object>(vals[i]);
		if (ep == nullptr) {
			continue;
		}
		const String ptype = ep->get("type");
		PipeKind kind = PK_NONE;
		if (ptype == "pipe") {
			kind = PK_PIPE;
		} else if (ptype == "infinity-pipe") {
			kind = PK_INFINITY_PIPE;
		} else if (ptype == "pipe-to-ground") {
			kind = PK_PIPE_TO_GROUND;
		} else if (ptype == "storage-tank") {
			kind = PK_STORAGE_TANK;
		}
		if (kind == PK_NONE) {
			continue;
		}
		const int32_t pid = static_cast<int32_t>(ep->get("id"));
		PipeProtoInfo info;
		info.kind = kind;
		info.box_min = ep->get("box_min");
		info.box_max = ep->get("box_max");
		p_cache.protos[pid] = info;
	}
}

bool HighlightNative::_extract_pipe_entity(const WorldPipeCache &p_cache, const Variant &p_rec_var, PipeEntity &r_out) const {
	static const StringName sn_proto_id("proto_id");
	static const StringName sn_extra("extra");
	static const StringName sn_key("key");
	static const StringName sn_unit("unit");
	static const StringName sn_dir("dir");
	static const StringName sn_pos("pos");
	static const String s_gh("gh");
	static const String s_pc("pc");
	static const String s_pc_mod("pc_mod");

	Object *rec_obj = Object::cast_to<Object>(p_rec_var);
	if (rec_obj == nullptr) {
		return false;
	}
	// Check proto_id before extra: ~99% of factory chunk entities are not pipes, skipping Dictionary lookup & refcount.
	const int32_t pid = static_cast<int32_t>(rec_obj->get(sn_proto_id));
	auto it = p_cache.protos.find(pid);
	if (it == p_cache.protos.end() || it->second.kind == PK_NONE) {
		return false;
	}
	const Variant extra_var = rec_obj->get(sn_extra);
	if (extra_var.get_type() != Variant::DICTIONARY) {
		return false;
	}
	const Dictionary extra = extra_var;
	if (extra.has(s_gh)) {
		return false;
	}
	r_out.rec = p_rec_var;
	r_out.key_var = rec_obj->get(sn_key);
	r_out.key = _make_key(r_out.key_var);
	r_out.unit = static_cast<int64_t>(rec_obj->get(sn_unit));
	r_out.proto_id = pid;
	r_out.kind = it->second.kind;
	r_out.dir = static_cast<int32_t>(rec_obj->get(sn_dir));
	r_out.pc = static_cast<int32_t>(extra.get(s_pc, 0));
	r_out.pc_mod = extra.has(s_pc_mod);
	r_out.mirrored = extra.has("mi");
	r_out.pos = rec_obj->get(sn_pos);
	r_out.tx = static_cast<int32_t>(std::floor(r_out.pos.x));
	r_out.ty = static_cast<int32_t>(std::floor(r_out.pos.y));
	return true;
}

const HighlightNative::PipeChunkCache *HighlightNative::_ensure_chunk(WorldPipeCache &p_cache, const Dictionary &p_chunks,
		int32_t p_cx, int32_t p_cy, bool *r_rebuilt) {
	static const StringName sn_content_rev("content_rev");
	static const StringName sn_entities("entities");

	const int64_t ckey = pack_i32_pair(p_cx, p_cy);
	const Variant cv_var = p_chunks.get(Vector2i(p_cx, p_cy), Variant());
	Object *cv_obj = Object::cast_to<Object>(cv_var);
	if (cv_obj == nullptr) {
		p_cache.chunks.erase(ckey);
		return nullptr;
	}
	const int64_t inst_id = static_cast<int64_t>(cv_obj->get_instance_id());
	const int64_t rev = static_cast<int64_t>(cv_obj->get(sn_content_rev));
	auto it = p_cache.chunks.find(ckey);
	if (it != p_cache.chunks.end() && it->second.inst_id == inst_id && it->second.content_rev == rev) {
		return &it->second;
	}
	if (r_rebuilt != nullptr) {
		*r_rebuilt = true;
	}
	if (p_cache.chunks.size() > 8192) {
		p_cache.chunks.clear();
	}
	PipeChunkCache &cc = p_cache.chunks[ckey];
	cc.inst_id = inst_id;
	cc.content_rev = rev;
	cc.has_tank = false;
	cc.pipes.clear();
	cc.pipe_tile.fill(-1);
	cc.tank_tiles.clear();

	const Variant ents_var = cv_obj->get(sn_entities);
	if (ents_var.get_type() == Variant::DICTIONARY) {
		const Dictionary ents = ents_var;
		const Array vals = ents.values();
		cc.pipes.reserve(static_cast<size_t>(vals.size()));
		for (int64_t i = 0; i < vals.size(); ++i) {
			PipeEntity pe;
			if (!_extract_pipe_entity(p_cache, vals[i], pe)) {
				continue;
			}
			const int32_t idx = static_cast<int32_t>(cc.pipes.size());
			cc.pipes.push_back(pe);
			if (pe.kind == PK_STORAGE_TANK) {
				cc.has_tank = true;
				auto pit = p_cache.protos.find(pe.proto_id);
				if (pit != p_cache.protos.end()) {
					const Rect2 r = box_rect_for(pit->second.box_min, pit->second.box_max, pe.pos, pe.dir);
					const int32_t x0 = static_cast<int32_t>(std::floor(r.position.x));
					const int32_t y0 = static_cast<int32_t>(std::floor(r.position.y));
					const int32_t x1 = static_cast<int32_t>(std::ceil(r.position.x + r.size.x));
					const int32_t y1 = static_cast<int32_t>(std::ceil(r.position.y + r.size.y));
					for (int32_t ty = y0; ty < y1; ++ty) {
						for (int32_t tx = x0; tx < x1; ++tx) {
							cc.tank_tiles[pack_i32_pair(tx, ty)] = idx;
						}
					}
				}
			} else {
				const int32_t lx = pe.tx - p_cx * 32;
				const int32_t ly = pe.ty - p_cy * 32;
				if (lx >= 0 && lx < 32 && ly >= 0 && ly < 32) {
					cc.pipe_tile[static_cast<size_t>(ly * 32 + lx)] = idx;
				}
			}
		}
	}
	return &cc;
}

void HighlightNative::_note_chunk(PipelineJob &p_job, const Dictionary &p_chunks, Vector2 p_at,
		Dictionary &r_new_chunks) {
	const int32_t tx = static_cast<int32_t>(std::floor(p_at.x));
	const int32_t ty = static_cast<int32_t>(std::floor(p_at.y));
	const int32_t cx = floor_div32(tx);
	const int32_t cy = floor_div32(ty);
	const int64_t ckey = pack_i32_pair(cx, cy);
	if (p_job.touched_chunks.find(ckey) != p_job.touched_chunks.end()) {
		return;
	}
	const Variant cv_var = p_chunks.get(Vector2i(cx, cy), Variant());
	Object *cv_obj = Object::cast_to<Object>(cv_var);
	int64_t inst_id = -1;
	int64_t rev = -1;
	if (cv_obj != nullptr) {
		inst_id = static_cast<int64_t>(cv_obj->get_instance_id());
		rev = static_cast<int64_t>(cv_obj->get("content_rev"));
	}
	p_job.touched_chunks[ckey] = std::make_pair(inst_id, rev);
	Array pair;
	pair.resize(2);
	pair[0] = inst_id;
	pair[1] = rev;
	r_new_chunks[Vector2i(cx, cy)] = pair;
}

const HighlightNative::PipeEntity *HighlightNative::_pipe_at_tile(WorldPipeCache &p_cache, const Dictionary &p_chunks,
		int32_t p_tx, int32_t p_ty, bool *r_rebuilt) {
	const int32_t cx = floor_div32(p_tx);
	const int32_t cy = floor_div32(p_ty);
	const PipeChunkCache *cc = _ensure_chunk(p_cache, p_chunks, cx, cy, r_rebuilt);
	if (cc == nullptr) {
		return nullptr;
	}
	const int32_t lx = p_tx - cx * 32;
	const int32_t ly = p_ty - cy * 32;
	if (lx < 0 || lx >= 32 || ly < 0 || ly >= 32) {
		return nullptr;
	}
	const int32_t idx = cc->pipe_tile[static_cast<size_t>(ly * 32 + lx)];
	if (idx >= 0 && static_cast<size_t>(idx) < cc->pipes.size()) {
		return &cc->pipes[static_cast<size_t>(idx)];
	}
	return nullptr;
}

bool HighlightNative::_tanks_round(WorldPipeCache &p_cache, const Dictionary &p_chunks,
		int32_t p_tx, int32_t p_ty, bool *r_rebuilt) {
	const int32_t cx = floor_div32(p_tx);
	const int32_t cy = floor_div32(p_ty);
	const int32_t ix = posmod_i(p_tx, 32);
	const int32_t iy = posmod_i(p_ty, 32);
	const int32_t dy0 = (iy < 2) ? -1 : 0;
	const int32_t dy1 = (iy > 29) ? 1 : 0;
	const int32_t dx0 = (ix < 2) ? -1 : 0;
	const int32_t dx1 = (ix > 29) ? 1 : 0;
	for (int32_t dy = dy0; dy <= dy1; ++dy) {
		for (int32_t dx = dx0; dx <= dx1; ++dx) {
			const PipeChunkCache *cc = _ensure_chunk(p_cache, p_chunks, cx + dx, cy + dy, r_rebuilt);
			if (cc != nullptr && cc->has_tank) {
				return true;
			}
		}
	}
	return false;
}

const HighlightNative::PipeEntity *HighlightNative::_at_tile(WorldPipeCache &p_cache, const Dictionary &p_chunks,
		int32_t p_tx, int32_t p_ty, bool p_tank_only, bool *r_rebuilt) {
	if (!p_tank_only) {
		const PipeEntity *p = _pipe_at_tile(p_cache, p_chunks, p_tx, p_ty, r_rebuilt);
		if (p != nullptr) {
			return p;
		}
	} else {
		if (!_tanks_round(p_cache, p_chunks, p_tx, p_ty, r_rebuilt)) {
			return nullptr;
		}
		if (_pipe_at_tile(p_cache, p_chunks, p_tx, p_ty, r_rebuilt) != nullptr) {
			return nullptr;
		}
	}
	const int32_t cx = floor_div32(p_tx);
	const int32_t cy = floor_div32(p_ty);
	const int32_t ix = posmod_i(p_tx, 32);
	const int32_t iy = posmod_i(p_ty, 32);
	const int32_t dy0 = (iy < 3) ? -1 : 0;
	const int32_t dy1 = (iy > 28) ? 1 : 0;
	const int32_t dx0 = (ix < 3) ? -1 : 0;
	const int32_t dx1 = (ix > 28) ? 1 : 0;
	const int64_t tkey = pack_i32_pair(p_tx, p_ty);
	for (int32_t dy = dy0; dy <= dy1; ++dy) {
		for (int32_t dx = dx0; dx <= dx1; ++dx) {
			const PipeChunkCache *cc = _ensure_chunk(p_cache, p_chunks, cx + dx, cy + dy, r_rebuilt);
			if (cc == nullptr || !cc->has_tank) {
				continue;
			}
			auto it = cc->tank_tiles.find(tkey);
			if (it != cc->tank_tiles.end()) {
				return &cc->pipes[static_cast<size_t>(it->second)];
			}
		}
	}
	return nullptr;
}

void HighlightNative::_tank_ports_for(const PipelineJob &p_job, const PipeEntity &p_tank,
		std::vector<std::pair<Vector2i, Vector2i>> &r_ports) const {
	r_ports.clear();
	auto it = p_job.tank_ports.find(p_tank.proto_id);
	if (it == p_job.tank_ports.end()) {
		return;
	}
	for (const TankPortDef &def : it->second) {
		const float dx = p_tank.mirrored ? -def.dx : def.dx;
		const int32_t facing = p_tank.mirrored ? 16 - def.way : def.way;
		const Vector2 own = p_tank.pos + turn_dir_vec(Vector2(dx, def.dy), p_tank.dir);
		const Vector2 way = dir_unit_vec(facing + p_tank.dir).round();
		const Vector2i own_t(static_cast<int32_t>(std::floor(own.x)), static_cast<int32_t>(std::floor(own.y)));
		const Vector2 next_p = own + way;
		const Vector2i next_t(static_cast<int32_t>(std::floor(next_p.x)), static_cast<int32_t>(std::floor(next_p.y)));
		r_ports.emplace_back(own_t, next_t);
	}
}

int64_t HighlightNative::pipeline_begin(Object *p_world, const Dictionary &p_eprops, Object *p_root,
		int64_t p_cap, bool p_show_joints, bool p_collect_lists) {
	if (p_world == nullptr || p_root == nullptr || p_cap <= 0) {
		return 0;
	}
	if (_world_caches.size() > 32) {
		for (auto it = _world_caches.begin(); it != _world_caches.end();) {
			if (ObjectDB::get_instance(ObjectID(it->first)) == nullptr) {
				it = _world_caches.erase(it);
			} else {
				++it;
			}
		}
	}
	const uint64_t wid = static_cast<uint64_t>(p_world->get_instance_id());
	WorldPipeCache &wcache = _world_caches[wid];
	_sync_world_protos(wcache, p_world);

	PipeEntity root_pe;
	if (!_extract_pipe_entity(wcache, Variant(p_root), root_pe)) {
		return 0;
	}

	const int64_t jid = _next_job_id++;
	PipelineJob &job = _jobs[jid];
	job.world = p_world;
	job.world_id = wid;
	job.cap = p_cap;
	job.show_joints = p_show_joints;
	job.collect_lists = p_collect_lists;

	// Only inspect eprops for pipe-to-ground / storage-tank prototypes (typically 2-6 entries, not 500+).
	static const String s_under("under");
	static const String s_x("x");
	static const String s_fb("fb");
	static const String s_fj("fj");
	for (const auto &kv : wcache.protos) {
		const PipeKind pkind = kv.second.kind;
		if (pkind != PK_PIPE_TO_GROUND && pkind != PK_STORAGE_TANK) {
			continue;
		}
		const int32_t pid = kv.first;
		const Variant ep_var = p_eprops.get(pid, Variant());
		if (ep_var.get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary ep = ep_var;
		if (pkind == PK_PIPE_TO_GROUND && ep.has(s_under)) {
			job.under_reach[pid] = static_cast<int32_t>(ep.get(s_under, 10.0));
		}
		if (pkind == PK_STORAGE_TANK) {
			const Variant x_var = ep.get(s_x, Variant());
			if (x_var.get_type() == Variant::DICTIONARY) {
				const Dictionary x = x_var;
				Variant fb = x.get(s_fb, Variant());
				if (fb.get_type() != Variant::ARRAY) {
					fb = x.get(s_fj, Variant());
				}
				if (fb.get_type() == Variant::ARRAY) {
					const Array fb_arr = fb;
					std::vector<TankPortDef> defs;
					defs.reserve(static_cast<size_t>(fb_arr.size()));
					for (int64_t j = 0; j < fb_arr.size(); ++j) {
						if (fb_arr[j].get_type() != Variant::ARRAY) {
							continue;
						}
						const Array c = fb_arr[j];
						if (c.size() < 3) {
							continue;
						}
						TankPortDef d;
						d.dx = static_cast<float>(c[0]);
						d.dy = static_cast<float>(c[1]);
						d.way = static_cast<int32_t>(c[2]);
						defs.push_back(d);
					}
					if (!defs.empty()) {
						job.tank_ports[pid] = std::move(defs);
					}
				}
			}
		}
	}

	job.queue.push_back(root_pe);
	job.queued.insert(root_pe.key);
	return jid;
}

Dictionary HighlightNative::pipeline_step(int64_t p_job_id, const Variant &p_owner_dict, const Variant &p_flood_ref,
		int64_t p_deadline_usec, int64_t p_max_step) {
	return _pipeline_step_impl(p_job_id, p_owner_dict, p_flood_ref, p_deadline_usec, p_max_step, false);
}

Dictionary HighlightNative::pipeline_step_capped(int64_t p_job_id, const Variant &p_owner_dict, const Variant &p_flood_ref,
		int64_t p_deadline_usec, int64_t p_max_step, bool p_strict_deadline) {
	return _pipeline_step_impl(p_job_id, p_owner_dict, p_flood_ref, p_deadline_usec, p_max_step, p_strict_deadline);
}

Dictionary HighlightNative::_pipeline_step_impl(int64_t p_job_id, const Variant &p_owner_dict, const Variant &p_flood_ref,
		int64_t p_deadline_usec, int64_t p_max_step, bool p_strict_deadline) {
	Dictionary res;
	auto jit = _jobs.find(p_job_id);
	if (jit == _jobs.end()) {
		res["finished"] = true;
		res["capped"] = false;
		return res;
	}
	PipelineJob &job = jit->second;
	if (job.finished) {
		res["finished"] = true;
		res["capped"] = job.capped;
		return res;
	}
	Object *world_obj = ObjectDB::get_instance(ObjectID(job.world_id));
	if (world_obj == nullptr) {
		job.finished = true;
		res["finished"] = true;
		res["capped"] = job.capped;
		return res;
	}
	WorldPipeCache &wcache = _world_caches[job.world_id];
	_sync_world_protos(wcache, world_obj);

	const Variant chunks_var = world_obj->get("chunks");
	const Dictionary chunks = (chunks_var.get_type() == Variant::DICTIONARY) ? Dictionary(chunks_var) : Dictionary();
	const bool has_owner = p_owner_dict.get_type() == Variant::DICTIONARY;
	Dictionary owner_dict = has_owner ? Dictionary(p_owner_dict) : Dictionary();

	Array new_nodes;
	std::vector<int64_t> new_units_vec;
	Dictionary new_chunks;
	Array displaced;
	Dictionary prev_owner;
	Array new_queued_keys;
	Array new_done_keys;

	struct Neighbour {
		PipeEntity entity;
		bool is_under;
		Vector2 at;
		Vector2 axis;
	};
	std::vector<Neighbour> nbs;
	nbs.reserve(8);
	std::vector<std::pair<Vector2i, Vector2i>> ports;
	std::vector<std::pair<Vector2i, Vector2i>> other_ports;

	int64_t step_count = 0;
	Time *time_sing = Time::get_singleton();
	bool paused = false;

	while (!job.queue.empty()) {
		if (job.nodes_count >= job.cap) {
			job.capped = true;
			job.finished = true;
			break;
		}
		const PipeEntity r = job.queue.front();
		job.queue.pop_front();
		job.done_keys.insert(r.key);
		if (job.collect_lists) {
			new_done_keys.append(r.key_var);
		}
		new_nodes.append(r.rec);
		job.nodes_count += 1;
		if (r.unit > 0) {
			new_units_vec.push_back(r.unit);
		}
		if (has_owner) {
			const Variant before = owner_dict.get(r.key_var, Variant());
			if (before.get_type() != Variant::NIL && before != p_flood_ref) {
				displaced.append(before);
				prev_owner[r.key_var] = before;
			}
			owner_dict[r.key_var] = p_flood_ref;
		}
		_note_chunk(job, chunks, r.pos, new_chunks);

		bool step_rebuilt = false;
		nbs.clear();
		if (r.kind == PK_PIPE || r.kind == PK_INFINITY_PIPE) {
			const bool own_mask = !r.pc_mod;
			for (int32_t i = 0; i < 4; ++i) {
				const bool connected = (r.pc & (1 << i)) != 0;
				if (!connected && !own_mask) {
					continue;
				}
				const bool tank_only = !connected;
				const int32_t nx = r.tx + kPipeStepsX[i];
				const int32_t ny = r.ty + kPipeStepsY[i];
				if (!tank_only) {
					_note_chunk(job, chunks, Vector2(static_cast<float>(nx), static_cast<float>(ny)), new_chunks);
				}
				const PipeEntity *o = _at_tile(wcache, chunks, nx, ny, tank_only, &step_rebuilt);
				if (o == nullptr) {
					continue;
				}
				if (tank_only && o->kind != PK_STORAGE_TANK) {
					continue;
				}
				const int32_t back = (i + 2) % 4;
				const Vector2 at(static_cast<float>(r.tx) + 0.5f + static_cast<float>(kPipeStepsX[i]) * 0.5f,
						static_cast<float>(r.ty) + 0.5f + static_cast<float>(kPipeStepsY[i]) * 0.5f);
				const Vector2 axis(static_cast<float>(kPipeStepsX[i]), static_cast<float>(kPipeStepsY[i]));
				if (o->kind == PK_PIPE || o->kind == PK_INFINITY_PIPE) {
					if ((o->pc & (1 << back)) != 0) {
						nbs.push_back({*o, false, at, axis});
					}
				} else if (o->kind == PK_PIPE_TO_GROUND) {
					if (o->dir == back * 4) {
						nbs.push_back({*o, false, at, axis});
					}
				} else if (o->kind == PK_STORAGE_TANK) {
					_tank_ports_for(job, *o, ports);
					for (const auto &pt : ports) {
						if (pt.second.x == r.tx && pt.second.y == r.ty) {
							nbs.push_back({*o, false, at, axis});
							break;
						}
					}
				}
			}
		} else if (r.kind == PK_PIPE_TO_GROUND) {
			const int32_t open = (r.dir >> 2) & 3;
			if (!r.pc_mod || (r.pc & (1 << open)) != 0) {
				const int32_t nx = r.tx + kPipeStepsX[open];
				const int32_t ny = r.ty + kPipeStepsY[open];
				_note_chunk(job, chunks, Vector2(static_cast<float>(nx), static_cast<float>(ny)), new_chunks);
				const PipeEntity *o = _at_tile(wcache, chunks, nx, ny, false, &step_rebuilt);
				if (o != nullptr) {
					const int32_t back = (open + 2) % 4;
					const Vector2 at(static_cast<float>(r.tx) + 0.5f + static_cast<float>(kPipeStepsX[open]) * 0.5f,
							static_cast<float>(r.ty) + 0.5f + static_cast<float>(kPipeStepsY[open]) * 0.5f);
					const Vector2 axis(static_cast<float>(kPipeStepsX[open]), static_cast<float>(kPipeStepsY[open]));
					if (o->kind == PK_PIPE || o->kind == PK_INFINITY_PIPE) {
						if ((o->pc & (1 << back)) != 0) {
							nbs.push_back({*o, false, at, axis});
						}
					} else if (o->kind == PK_PIPE_TO_GROUND) {
						if (o->dir == back * 4) {
							nbs.push_back({*o, false, at, axis});
						}
					} else if (o->kind == PK_STORAGE_TANK) {
						_tank_ports_for(job, *o, ports);
						for (const auto &pt : ports) {
							if (pt.second.x == r.tx && pt.second.y == r.ty) {
								nbs.push_back({*o, false, at, axis});
								break;
							}
						}
					}
				}
			}
			int32_t reach = 10;
			auto rit = job.under_reach.find(r.proto_id);
			if (rit != job.under_reach.end()) {
				reach = rit->second;
			}
			const Vector2 back_step(static_cast<float>(-kPipeStepsX[open]), static_cast<float>(-kPipeStepsY[open]));
			for (int32_t k = 1; k <= reach; ++k) {
				_note_chunk(job, chunks, r.pos + back_step * static_cast<float>(k), new_chunks);
			}
			const int32_t back_dir = posmod_i(r.dir + 8, 16);
			for (int32_t k = 1; k <= reach; ++k) {
				const Vector2 probe = r.pos + back_step * static_cast<float>(k);
				const int32_t ptx = static_cast<int32_t>(std::floor(probe.x));
				const int32_t pty = static_cast<int32_t>(std::floor(probe.y));
				const PipeEntity *cand = _pipe_at_tile(wcache, chunks, ptx, pty, &step_rebuilt);
				if (cand != nullptr && cand->proto_id == r.proto_id && (cand->dir == r.dir || cand->dir == back_dir)) {
					if (cand->dir == back_dir) {
						const Vector2 diff = cand->pos - r.pos;
						const Vector2 uaxis = (diff.length_squared() > 0.0f) ? diff.normalized() : Vector2(0.0f, -1.0f);
						nbs.push_back({*cand, true, (r.pos + cand->pos) * 0.5f, uaxis});
					}
					break;
				}
			}
		} else if (r.kind == PK_STORAGE_TANK) {
			_tank_ports_for(job, r, ports);
			for (const auto &pt : ports) {
				const Vector2i own = pt.first;
				const Vector2i next = pt.second;
				const int32_t dx = next.x - own.x;
				const int32_t dy = next.y - own.y;
				const Vector2 at(static_cast<float>(own.x + next.x) * 0.5f + 0.5f,
						static_cast<float>(own.y + next.y) * 0.5f + 0.5f);
				const Vector2 axis(static_cast<float>(dx), static_cast<float>(dy));
				_note_chunk(job, chunks, Vector2(static_cast<float>(next.x), static_cast<float>(next.y)), new_chunks);
				const PipeEntity *o = _at_tile(wcache, chunks, next.x, next.y, false, &step_rebuilt);
				if (o == nullptr) {
					continue;
				}
				const int32_t back_idx = step_index(-dx, -dy);
				if (o->kind == PK_PIPE || o->kind == PK_INFINITY_PIPE) {
					if (!o->pc_mod || (back_idx >= 0 && (o->pc & (1 << back_idx)) != 0)) {
						nbs.push_back({*o, false, at, axis});
					}
				} else if (o->kind == PK_PIPE_TO_GROUND) {
					if (back_idx >= 0 && back_idx * 4 == o->dir) {
						nbs.push_back({*o, false, at, axis});
					}
				} else if (o->kind == PK_STORAGE_TANK && !(o->key == r.key)) {
					_tank_ports_for(job, *o, other_ports);
					for (const auto &op : other_ports) {
						if (op.first == next && op.second == own) {
							nbs.push_back({*o, false, at, axis});
							break;
						}
					}
				}
			}
		}

		for (const Neighbour &nb : nbs) {
			_note_chunk(job, chunks, nb.at, new_chunks);
			if (has_owner) {
				const Variant held = owner_dict.get(nb.entity.key_var, Variant());
				if (held.get_type() != Variant::NIL && held != p_flood_ref) {
					Object *held_obj = Object::cast_to<Object>(held);
					if (held_obj != nullptr && static_cast<bool>(held_obj->get("capped"))) {
						continue;
					}
				}
			}
			if (job.done_keys.find(nb.entity.key) == job.done_keys.end()) {
				if (nb.is_under) {
					if (job.collect_lists) {
						Array pair;
						pair.resize(2);
						pair[0] = r.pos;
						pair[1] = nb.entity.pos;
						job.unders.append(pair);
					}
					const Vector2 d = nb.entity.pos - r.pos;
					const float dlen = d.length();
					const Vector2 axis = (dlen > 0.0f) ? (d / dlen) : Vector2(0.0f, -1.0f);
					const int32_t steps = static_cast<int32_t>(std::round(dlen));
					for (int32_t k = 1; k < steps; ++k) {
						emit_pipe_quad(r.pos + axis * static_cast<float>(k), axis, kPipeUnderHalf, kPipeLift,
								job.uv3, job.uuv, job.ui);
					}
				} else {
					if (job.collect_lists) {
						Array pair;
						pair.resize(2);
						pair[0] = nb.at;
						pair[1] = nb.axis;
						job.joints.append(pair);
					}
					if (job.show_joints) {
						emit_pipe_quad(nb.at, nb.axis, kPipeJointHalf, kPipeLift, job.jv, job.juv, job.ji);
					}
				}
			}
			if (job.queued.find(nb.entity.key) == job.queued.end()) {
				job.queued.insert(nb.entity.key);
				job.queue.push_back(nb.entity);
				new_queued_keys.append(nb.entity.key_var);
			}
		}

		step_count += 1;
		if (p_strict_deadline) {
			if (step_rebuilt || (step_count & 7) == 0) {
				if ((p_max_step > 0 && step_count >= p_max_step)
						|| (static_cast<int64_t>(time_sing->get_ticks_usec()) > p_deadline_usec)) {
					paused = true;
					break;
				}
			}
		} else if ((step_count & 7) == 0 && step_count >= 32) {
			if ((p_max_step > 0 && step_count >= p_max_step)
					|| (static_cast<int64_t>(time_sing->get_ticks_usec()) > p_deadline_usec)) {
				paused = true;
				break;
			}
		}
	}

	if (!paused) {
		job.finished = true;
	}

	PackedInt64Array new_units;
	if (!new_units_vec.empty()) {
		new_units.resize(static_cast<int64_t>(new_units_vec.size()));
		std::memcpy(new_units.ptrw(), new_units_vec.data(), new_units_vec.size() * sizeof(int64_t));
	}

	res["finished"] = job.finished;
	res["capped"] = job.capped;
	res["new_nodes"] = new_nodes;
	res["new_units"] = new_units;
	res["new_chunks"] = new_chunks;
	res["displaced"] = displaced;
	res["prev_owner"] = prev_owner;
	if (!job.finished) {
		res["new_queued_keys"] = new_queued_keys;
	} else {
		PackedVector3Array jv;
		PackedVector2Array juv;
		PackedInt32Array ji;
		pack_quad_arrays(job.jv, job.juv, job.ji, jv, juv, ji);
		PackedVector3Array uv3;
		PackedVector2Array uuv;
		PackedInt32Array ui;
		pack_quad_arrays(job.uv3, job.uuv, job.ui, uv3, uuv, ui);
		res["jv"] = jv;
		res["juv"] = juv;
		res["ji"] = ji;
		res["uv3"] = uv3;
		res["uuv"] = uuv;
		res["ui"] = ui;
		if (job.collect_lists) {
			res["joints"] = job.joints;
			res["unders"] = job.unders;
			res["new_done_keys"] = new_done_keys;
		}
	}
	return res;
}

void HighlightNative::pipeline_drop(int64_t p_job_id) {
	_jobs.erase(p_job_id);
}

void HighlightNative::pipeline_clear_cache() {
	_world_caches.clear();
}

void HighlightNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("union_rects", "rects"), &HighlightNative::union_rects);
	ClassDB::bind_method(D_METHOD("outline_rects", "rects", "w"), &HighlightNative::outline_rects);
	ClassDB::bind_method(D_METHOD("roboport_coverage", "positions", "lrs", "crs", "edge", "edge_w"), &HighlightNative::roboport_coverage);
	ClassDB::bind_method(D_METHOD("roboport_network", "all_pos", "all_lr", "all_cr", "all_units", "start_unit", "start_pos", "start_lr", "start_cr", "default_cr", "from_game"), &HighlightNative::roboport_network);
	ClassDB::bind_method(D_METHOD("build_area_mesh", "area_marks", "lift", "hills_on", "tile_step"), &HighlightNative::build_area_mesh);
	ClassDB::bind_method(D_METHOD("build_area_mesh_capped", "area_marks", "lift", "hills_on", "tile_step", "max_quads"), &HighlightNative::build_area_mesh_capped);
	ClassDB::bind_method(D_METHOD("union_rows", "list", "band_max"), &HighlightNative::union_rows);
	ClassDB::bind_method(D_METHOD("build_trapezoid_mesh", "quads", "lift", "step", "color"), &HighlightNative::build_trapezoid_mesh);
	ClassDB::bind_method(D_METHOD("build_pipeline_quads", "centers_axes", "half_size", "lift"), &HighlightNative::build_pipeline_quads);
	ClassDB::bind_method(D_METHOD("pipeline_begin", "world", "eprops", "root", "cap", "show_joints", "collect_lists"), &HighlightNative::pipeline_begin);
	ClassDB::bind_method(D_METHOD("pipeline_step", "job_id", "owner_dict", "flood_ref", "deadline_usec", "max_step"), &HighlightNative::pipeline_step);
	ClassDB::bind_method(D_METHOD("pipeline_step_capped", "job_id", "owner_dict", "flood_ref", "deadline_usec", "max_step", "strict_deadline"), &HighlightNative::pipeline_step_capped);
	ClassDB::bind_method(D_METHOD("pipeline_drop", "job_id"), &HighlightNative::pipeline_drop);
	ClassDB::bind_method(D_METHOD("pipeline_clear_cache"), &HighlightNative::pipeline_clear_cache);
}

} // namespace godot
