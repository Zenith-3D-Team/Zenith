// SPDX-License-Identifier: GPL-3.0-or-later
#include "player_tools_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

using namespace godot;

namespace {

static constexpr double kPi = 3.14159265358979323846;
static constexpr double kTau = kPi * 2.0;

static inline int posmod_i(int a, int m) {
	if (m <= 0) {
		return 0;
	}
	int r = a % m;
	return r < 0 ? r + m : r;
}

static inline double clamp_d(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

static inline double lerp_d(double a, double b, double t) {
	return a + (b - a) * t;
}

static inline double fposmod_d(double x, double y) {
	if (y <= 0.0) {
		return 0.0;
	}
	double r = std::fmod(x, y);
	return r < 0.0 ? r + y : r;
}

static inline double move_toward_d(double from, double to, double delta) {
	double d = to - from;
	if (std::abs(d) <= delta) {
		return to;
	}
	return from + (d > 0.0 ? delta : -delta);
}

static inline uint64_t splitmix64(uint64_t x) {
	x += 0x9e3779b97f4a7c15ULL;
	x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
	x = (x ^ (x >> 27)) * 0x94d049bb133111ebULL;
	return x ^ (x >> 31);
}

static inline void mix_u64(uint64_t &a, uint64_t &b, uint64_t v) {
	a = splitmix64(a ^ v);
	b = splitmix64(b + v + 0x517cc1b727220a95ULL);
}

static inline Vector2 turn_dir16(const Vector2 &v, int dir) {
	const double yaw = (double)dir / 16.0 * kTau;
	const double c = std::cos(yaw);
	const double s = std::sin(yaw);
	return Vector2((real_t)((double)v.x * c - (double)v.y * s), (real_t)((double)v.x * s + (double)v.y * c));
}

static inline Vector2 dir_vector16(int dir) {
	return turn_dir16(Vector2(0.0f, -1.0f), dir);
}

static inline double angle_to_2d(const Vector2 &a, const Vector2 &b) {
	return std::atan2((double)a.x * (double)b.y - (double)a.y * (double)b.x,
			(double)a.x * (double)b.x + (double)a.y * (double)b.y);
}

static inline Vector2i chunk_of_pt(const Vector2 &p) {
	return Vector2i((int32_t)std::floor((double)p.x / 32.0), (int32_t)std::floor((double)p.y / 32.0));
}

static inline int64_t chunk_key_i64(int32_t cx, int32_t cy) {
	return ((int64_t)cx << 32) | (int64_t)(uint32_t)cy;
}

struct JointKey {
	int64_t x2;
	int64_t y2;
	int32_t layer;
	bool operator==(const JointKey &o) const {
		return x2 == o.x2 && y2 == o.y2 && layer == o.layer;
	}
};

struct JointKeyHash {
	size_t operator()(const JointKey &k) const {
		uint64_t h = splitmix64((uint64_t)k.x2);
		h = splitmix64(h ^ (uint64_t)k.y2);
		h = splitmix64(h ^ (uint64_t)k.layer);
		return (size_t)h;
	}
};

static inline JointKey make_joint_key(const Vector2 &at, int32_t layer) {
	return { (int64_t)std::llround((double)at.x * 2.0), (int64_t)std::llround((double)at.y * 2.0), layer };
}

static std::vector<std::pair<double, double>> merge_spans(std::vector<std::pair<double, double>> &spans) {
	std::sort(spans.begin(), spans.end(), [](const auto &a, const auto &b) {
		return a.first < b.first;
	});
	std::vector<std::pair<double, double>> out;
	for (const auto &s : spans) {
		if (!out.empty() && s.first <= out.back().second) {
			out.back().second = std::max(out.back().second, s.second);
		} else {
			out.push_back(s);
		}
	}
	return out;
}

} // namespace

PlayerToolsNative::PlayerToolsNative()
		: sn_centres("centres"),
		  sn_axes("axes"),
		  sn_ys("ys"),
		  sn_last("last"),
		  sn_used_chunks("used_chunks"),
		  sn_speed("speed"),
		  sn_combat("combat"),
		  sn_fire_timer("fire_timer"),
		  sn_fall("fall"),
		  sn_root_rot_x("root_rot_x"),
		  sn_root_pos("root_pos"),
		  sn_run_phase("run_phase"),
		  sn_footfalls("footfalls"),
		  sn_right_foot("right_foot"),
		  sn_stride("stride"),
		  sn_hold_pickaxe("hold_pickaxe"),
		  sn_hold_pistol("hold_pistol"),
		  sn_anim_choice("anim_choice"),
		  sn_anim_rate("anim_rate") {
}

// --- Highlight key hashing ---

void PlayerToolsNative::highlight_hash_reset() {
	hash_a = 0xcbf29ce484222325ULL;
	hash_b = 0x9e3779b97f4a7c15ULL;
}

void PlayerToolsNative::highlight_hash_int(int64_t p_v) {
	mix_u64(hash_a, hash_b, (uint64_t)p_v);
}

void PlayerToolsNative::highlight_hash_float(double p_v) {
	uint64_t bits = 0;
	double v = (p_v == 0.0) ? 0.0 : p_v;
	std::memcpy(&bits, &v, sizeof(bits));
	mix_u64(hash_a, hash_b, bits);
}

void PlayerToolsNative::highlight_hash_vec2(const Vector2 &p_v) {
	highlight_hash_float((double)p_v.x);
	highlight_hash_float((double)p_v.y);
}

void PlayerToolsNative::highlight_hash_str(const String &p_s) {
	mix_u64(hash_a, hash_b, (uint64_t)p_s.hash());
	mix_u64(hash_a, hash_b, (uint64_t)p_s.length());
}

void PlayerToolsNative::highlight_hash_ints(const PackedInt32Array &p_arr) {
	const int64_t n = p_arr.size();
	mix_u64(hash_a, hash_b, (uint64_t)n);
	const int32_t *r = p_arr.ptr();
	for (int64_t i = 0; i < n; i++) {
		mix_u64(hash_a, hash_b, (uint64_t)(uint32_t)r[i]);
	}
}

bool PlayerToolsNative::highlight_hash_commit() {
	if (prev_hash_valid && prev_hash_a == hash_a && prev_hash_b == hash_b) {
		return true;
	}
	prev_hash_valid = true;
	prev_hash_a = hash_a;
	prev_hash_b = hash_b;
	return false;
}

void PlayerToolsNative::highlight_hash_invalidate() {
	prev_hash_valid = false;
}

// --- Picking & spatial helpers ---

int PlayerToolsNative::yaw_direction(double p_yaw) {
	return posmod_i((int)std::llround(-p_yaw / kTau * 16.0), 16);
}

double PlayerToolsNative::snap_coord(double p_v, int p_size) {
	if (posmod_i(p_size, 2) == 1) {
		return std::floor(p_v) + 0.5;
	}
	return std::floor(p_v + 0.5);
}

Vector2 PlayerToolsNative::snap_pos(const Vector2 &p_at, const Vector2i &p_size, bool p_straight_rail) {
	if (p_straight_rail) {
		return Vector2((real_t)(std::floor((double)p_at.x / 2.0) * 2.0 + 1.0),
				(real_t)(std::floor((double)p_at.y / 2.0) * 2.0 + 1.0));
	}
	return Vector2((real_t)snap_coord((double)p_at.x, p_size.x), (real_t)snap_coord((double)p_at.y, p_size.y));
}

int PlayerToolsNative::wire_coord(double p_v, bool p_wire_floor) {
	return p_wire_floor ? (int)std::floor(p_v * 256.0) : (int)(p_v * 256.0);
}

bool PlayerToolsNative::in_reach(const Vector2 &p_char_pos, const Vector2 &p_pos, const Vector2i &p_size, double p_build_reach) {
	const double hx = (double)p_size.x * 0.5;
	const double hy = (double)p_size.y * 0.5;
	const double dx = std::max(0.0, std::abs((double)p_char_pos.x - (double)p_pos.x) - hx);
	const double dy = std::max(0.0, std::abs((double)p_char_pos.y - (double)p_pos.y) - hy);
	return std::hypot(dx, dy) <= p_build_reach;
}

Vector2 PlayerToolsNative::build_point_offset(const Vector3 &p_at, const Vector3 &p_normal,
		const Vector2i &p_tile_size, int p_build_dir, const Vector2 &p_ground) {
	if (std::abs((double)p_normal.y) > 0.5) {
		return p_ground;
	}
	Vector2i sz = p_tile_size;
	if (p_build_dir == 4 || p_build_dir == 12) {
		sz = Vector2i(sz.y, sz.x);
	}
	const double half = (std::abs((double)p_normal.x) > 0.5 ? (double)sz.x : (double)sz.y) * 0.5;
	return Vector2((real_t)((double)p_at.x + (double)p_normal.x * half),
			(real_t)((double)p_at.z + (double)p_normal.z * half));
}

Vector2 PlayerToolsNative::paste_centre_at(const Vector2 &p_at, const Vector2 &p_first_offset,
		const Vector2i &p_first_tile_size, int p_first_dir, int p_turn) {
	Vector2 offset = p_first_offset;
	const int turns = posmod_i(p_turn, 4);
	for (int t = 0; t < turns; t++) {
		offset = Vector2(-offset.y, offset.x);
	}
	Vector2i sz = p_first_tile_size;
	if (posmod_i(p_first_dir + p_turn * 4, 8) == 4) {
		sz = Vector2i(sz.y, sz.x);
	}
	const Vector2 on = p_at + offset;
	return Vector2((real_t)snap_coord((double)on.x, sz.x), (real_t)snap_coord((double)on.y, sz.y)) - offset;
}

int PlayerToolsNative::effective_build_dir(int p_type_kind, int p_build_dir, bool p_is_rail_attachment,
		bool p_non_rotatable, bool p_vt_eligible, bool p_has_fo) {
	if (p_is_rail_attachment) {
		return p_build_dir;
	}
	if (p_non_rotatable) {
		return 0;
	}
	// p_type_kind: 3 = assembler/furnace, 1 = storage-tank, 2 = straight-rail
	if (p_type_kind == 3 && !p_vt_eligible && p_has_fo) {
		return 0;
	}
	if (p_type_kind == 1) {
		return posmod_i(p_build_dir, 8) == 4 ? 4 : 0;
	}
	if (p_type_kind != 2) {
		return posmod_i(p_build_dir - posmod_i(p_build_dir, 4), 16);
	}
	return p_build_dir;
}

int PlayerToolsNative::hover_motion_fast(double p_dt_s, const Vector3 &p_cam_dir, const Vector3 &p_last_cam_dir,
		const Vector2 &p_screen, const Vector2 &p_last_screen, const Vector2 &p_focus_now,
		const Vector2 &p_last_focus, bool p_aims_center) {
	if (p_dt_s <= 0.0005 || p_dt_s >= 0.25) {
		return 0;
	}
	static constexpr double kHoverFastTurn = kPi * 0.5;
	static constexpr double kHoverFastMouse = 1200.0;
	static constexpr double kHoverRunSpeed = 3.0;
	bool hover_fast = false;
	if (p_last_cam_dir != Vector3() && p_cam_dir != Vector3()) {
		if ((double)p_cam_dir.angle_to(p_last_cam_dir) / p_dt_s > kHoverFastTurn) {
			hover_fast = true;
		}
	}
	if (!hover_fast && !p_aims_center && p_last_screen.is_finite()) {
		if ((double)p_screen.distance_to(p_last_screen) / p_dt_s > kHoverFastMouse) {
			hover_fast = true;
		}
	}
	bool running = false;
	if (p_last_focus.is_finite() && p_focus_now.is_finite()) {
		if ((double)p_focus_now.distance_to(p_last_focus) / p_dt_s > kHoverRunSpeed) {
			running = true;
		}
	}
	return (hover_fast ? 1 : 0) | (running ? 2 : 0);
}

int PlayerToolsNative::nearest_entity_unit(const PackedVector2Array &p_positions, const PackedInt32Array &p_units,
		const Vector2 &p_here) {
	const int64_t n = std::min(p_positions.size(), p_units.size());
	const Vector2 *pos = p_positions.ptr();
	const int32_t *units = p_units.ptr();
	int best = 0;
	double best_d = 1e30;
	for (int64_t i = 0; i < n; i++) {
		if (units[i] == 0) {
			continue;
		}
		const double d = (double)pos[i].distance_squared_to(p_here);
		if (d < best_d) {
			best_d = d;
			best = units[i];
		}
	}
	return best;
}

PackedFloat64Array PlayerToolsNative::rolling_stock_spot(const PackedVector2Array &p_positions,
		const PackedInt32Array &p_dirs, const Vector2 &p_at, int p_dir, double p_search_radius) {
	PackedFloat64Array out;
	out.resize(4);
	double *w = out.ptrw();
	w[0] = 0.0;
	w[1] = 0.0;
	w[2] = 0.0;
	w[3] = 0.0;
	const int64_t n = std::min(p_positions.size(), p_dirs.size());
	const Vector2 *pos = p_positions.ptr();
	const int32_t *dirs = p_dirs.ptr();
	double best_d = p_search_radius;
	int64_t best_idx = -1;
	for (int64_t i = 0; i < n; i++) {
		if (std::abs((double)pos[i].x - (double)p_at.x) > p_search_radius ||
				std::abs((double)pos[i].y - (double)p_at.y) > p_search_radius) {
			continue;
		}
		const double d = (double)pos[i].distance_to(p_at);
		if (d <= best_d) {
			best_d = d;
			best_idx = i;
		}
	}
	if (best_idx >= 0) {
		const int axis = posmod_i(dirs[best_idx], 8);
		w[0] = 1.0;
		w[1] = (double)pos[best_idx].x;
		w[2] = (double)pos[best_idx].y;
		w[3] = (double)(axis == posmod_i(p_dir, 8) ? p_dir : axis);
	}
	return out;
}

PackedVector2Array PlayerToolsNative::nearest_poles(const PackedVector2Array &p_positions,
		const PackedFloat32Array &p_wires, const Vector2 &p_pos, double p_held_wire, int p_max_count) {
	PackedVector2Array out;
	if (p_max_count <= 0 || p_held_wire <= 0.0) {
		return out;
	}
	const int64_t n = std::min(p_positions.size(), p_wires.size());
	const Vector2 *pos = p_positions.ptr();
	const float *wires = p_wires.ptr();
	struct Hit {
		double dist;
		Vector2 pos;
	};
	std::vector<Hit> hits;
	hits.reserve((size_t)n);
	for (int64_t i = 0; i < n; i++) {
		const double reach = std::min(p_held_wire, (double)wires[i]);
		const double dist = (double)pos[i].distance_to(p_pos);
		if (dist <= reach) {
			hits.push_back({ dist, pos[i] });
		}
	}
	const size_t take = std::min(hits.size(), (size_t)p_max_count);
	if (take < hits.size()) {
		std::partial_sort(hits.begin(), hits.begin() + (ptrdiff_t)take, hits.end(),
				[](const Hit &a, const Hit &b) { return a.dist < b.dist; });
	} else {
		std::sort(hits.begin(), hits.end(), [](const Hit &a, const Hit &b) { return a.dist < b.dist; });
	}
	out.resize((int64_t)take);
	Vector2 *w = out.ptrw();
	for (size_t i = 0; i < take; i++) {
		w[i] = hits[i].pos;
	}
	return out;
}

PackedInt32Array PlayerToolsNative::walk_input_encode(const Vector2 &p_input, const Vector3 &p_cam_right,
		const Vector3 &p_cam_forward) {
	PackedInt32Array out;
	out.resize(2);
	int32_t *w = out.ptrw();
	if ((double)p_input.length() <= 0.2) {
		w[0] = -1;
		w[1] = -1;
		return out;
	}
	const Vector3 world_dir = p_cam_right * p_input.x + p_cam_forward * p_input.y;
	const double angle = std::atan2((double)world_dir.x, -(double)world_dir.z);
	w[0] = posmod_i((int)std::llround(angle / (kTau / 8.0)), 8) * 2;
	w[1] = posmod_i((int)std::llround(angle / kTau * 1000.0), 1000);
	return out;
}

bool PlayerToolsNative::selection_touches(const Rect2 &p_box, const Rect2 &p_area) {
	return p_box.intersects(p_area.grow(0.01f));
}

Rect2 PlayerToolsNative::box_rect(const Vector2 &p_a, const Vector2 &p_b, const Vector2 &p_pos, int p_dir) {
	Vector2 a = p_a;
	Vector2 b = p_b;
	switch (posmod_i((int)std::llround((double)p_dir / 4.0), 4)) {
		case 1:
			a = Vector2(-p_b.y, p_a.x);
			b = Vector2(-p_a.y, p_b.x);
			break;
		case 2:
			a = -p_b;
			b = -p_a;
			break;
		case 3:
			a = Vector2(p_a.y, -p_b.x);
			b = Vector2(p_b.y, -p_a.x);
			break;
		default:
			break;
	}
	return Rect2(p_pos + a, b - a);
}

Rect2 PlayerToolsNative::selection_rect(const Vector2 &p_sel_min, const Vector2 &p_sel_max,
		const Vector2 &p_pos, int p_dir) {
	return box_rect(p_sel_min, p_sel_max, p_pos, p_dir);
}

Rect2 PlayerToolsNative::held_build_area(const Vector2 &p_pos, const Vector2i &p_size, const Vector2i &p_tile_size,
		bool p_has_cb, const Vector2 &p_cb_min, const Vector2 &p_cb_max) {
	if (p_has_cb) {
		Vector2 half((p_cb_max.x - p_cb_min.x) * 0.5f, (p_cb_max.y - p_cb_min.y) * 0.5f);
		if ((p_size.x != p_tile_size.x || p_size.y != p_tile_size.y) && p_size.x == p_tile_size.y) {
			half = Vector2(half.y, half.x);
		}
		return Rect2(p_pos - half, half * 2.0f).grow(-0.01f);
	}
	const Vector2 sz((real_t)p_size.x, (real_t)p_size.y);
	return Rect2(p_pos - sz * 0.5f, sz).grow(-0.05f);
}

bool PlayerToolsNative::check_rects_intersect(const Rect2 &p_area, const PackedVector2Array &p_positions,
		const PackedInt32Array &p_dirs, const PackedByteArray &p_has_cb, const PackedVector2Array &p_cb_min,
		const PackedVector2Array &p_cb_max, const PackedVector2Array &p_sel_min,
		const PackedVector2Array &p_sel_max) {
	const int64_t n = std::min({ p_positions.size(), p_dirs.size(), p_has_cb.size(),
			p_cb_min.size(), p_cb_max.size(), p_sel_min.size(), p_sel_max.size() });
	const Vector2 *pos = p_positions.ptr();
	const int32_t *dirs = p_dirs.ptr();
	const uint8_t *has_cb = p_has_cb.ptr();
	const Vector2 *cb_min = p_cb_min.ptr();
	const Vector2 *cb_max = p_cb_max.ptr();
	const Vector2 *sel_min = p_sel_min.ptr();
	const Vector2 *sel_max = p_sel_max.ptr();
	for (int64_t i = 0; i < n; i++) {
		const Rect2 other_rect = has_cb[i]
				? box_rect(cb_min[i], cb_max[i], pos[i], dirs[i])
				: box_rect(sel_min[i], sel_max[i], pos[i], dirs[i]);
		if (other_rect.size.x > 0.0f && other_rect.size.y > 0.0f && other_rect.intersects(p_area)) {
			return true;
		}
	}
	return false;
}

PackedInt32Array PlayerToolsNative::filter_selection_rects(const PackedVector2Array &p_sel_min,
		const PackedVector2Array &p_sel_max, const PackedVector2Array &p_positions,
		const PackedInt32Array &p_dirs, const Rect2 &p_area, int p_limit) {
	PackedInt32Array out;
	const int64_t n = std::min({ p_sel_min.size(), p_sel_max.size(), p_positions.size(), p_dirs.size() });
	const Rect2 grown = p_area.grow(0.01f);
	const Vector2 *smin = p_sel_min.ptr();
	const Vector2 *smax = p_sel_max.ptr();
	const Vector2 *pos = p_positions.ptr();
	const int32_t *dirs = p_dirs.ptr();
	for (int64_t i = 0; i < n; i++) {
		if (box_rect(smin[i], smax[i], pos[i], dirs[i]).intersects(grown)) {
			out.append((int32_t)i);
			if (p_limit > 0 && out.size() >= p_limit) {
				break;
			}
		}
	}
	return out;
}

// --- TrainVis ---

Vector2 PlayerToolsNative::train_vis_rail_vec(int p_dir) {
	static constexpr double kSteps[4][2] = {
		{ 0.0, -1.0 },
		{ 1.0, -2.0 },
		{ 1.0, -1.0 },
		{ 2.0, -1.0 },
	};
	const int d = posmod_i(p_dir, 16);
	Vector2 v((real_t)kSteps[d % 4][0], (real_t)kSteps[d % 4][1]);
	const int q = d / 4;
	for (int i = 0; i < q; i++) {
		v = Vector2(-v.y, v.x);
	}
	return v.normalized();
}

Dictionary PlayerToolsNative::train_vis_boxes(const PackedVector2Array &p_end_a_pos, const PackedInt32Array &p_end_a_dir,
		const PackedInt32Array &p_end_a_layer, const PackedVector2Array &p_end_b_pos,
		const PackedInt32Array &p_end_b_dir, const PackedInt32Array &p_end_b_layer,
		const PackedVector2Array &p_rail_pos, const PackedInt64Array &p_rail_keys,
		const Vector2 &p_stop_pos, int p_stop_dir, int p_count, double p_el_y) const {
	Dictionary out;
	PackedVector2Array centres;
	PackedVector2Array axes;
	PackedFloat32Array box_ys;
	PackedByteArray last_flags;
	PackedVector2Array used_chunks_vec;

	if (p_count <= 0) {
		out[sn_centres] = centres;
		out[sn_axes] = axes;
		out[sn_ys] = box_ys;
		out[sn_last] = last_flags;
		out[sn_used_chunks] = PackedInt32Array();
		return out;
	}

	static constexpr double kPitch = 7.0;
	static constexpr double kJoints = 4.0;
	static constexpr double kFront = 2.0;
	static constexpr double kLook = 8.5;
	static constexpr int kCurveSteps = 6;
	static constexpr int kMaxRails = 400;

	const int64_t nr = std::min({ p_end_a_pos.size(), p_end_a_dir.size(), p_end_a_layer.size(),
			p_end_b_pos.size(), p_end_b_dir.size(), p_end_b_layer.size(), p_rail_pos.size(), p_rail_keys.size() });
	if (nr <= 0) {
		out[sn_centres] = centres;
		out[sn_axes] = axes;
		out[sn_ys] = box_ys;
		out[sn_last] = last_flags;
		out[sn_used_chunks] = PackedInt32Array();
		return out;
	}

	struct RailEnd {
		Vector2 pos;
		int32_t dir;
		int32_t layer;
	};
	struct JointEntry {
		int64_t key;
		RailEnd here;
		RailEnd other;
		Vector2 rail_pos;
	};

	const Vector2 *ea_p = p_end_a_pos.ptr();
	const int32_t *ea_d = p_end_a_dir.ptr();
	const int32_t *ea_l = p_end_a_layer.ptr();
	const Vector2 *eb_p = p_end_b_pos.ptr();
	const int32_t *eb_d = p_end_b_dir.ptr();
	const int32_t *eb_l = p_end_b_layer.ptr();
	const Vector2 *rp = p_rail_pos.ptr();
	const int64_t *rk = p_rail_keys.ptr();

	// Index rails by chunk and lazily populate joints matching TrainVis._joined
	std::unordered_map<int64_t, std::vector<int64_t>> rails_by_chunk;
	for (int64_t i = 0; i < nr; i++) {
		const Vector2i c = chunk_of_pt(rp[i]);
		rails_by_chunk[chunk_key_i64(c.x, c.y)].push_back(i);
	}

	std::unordered_map<JointKey, std::vector<JointEntry>, JointKeyHash> joints;
	std::unordered_set<int64_t> read_chunks;
	std::vector<int32_t> used_chunks_flat;
	std::unordered_set<int64_t> used_chunks_set;

	auto query_joined = [&](const Vector2 &at, int32_t layer) -> const std::vector<JointEntry> * {
		const Vector2i c0 = chunk_of_pt(at - Vector2((real_t)kLook, (real_t)kLook));
		const Vector2i c1 = chunk_of_pt(at + Vector2((real_t)kLook, (real_t)kLook));
		for (int32_t cy = c0.y; cy <= c1.y; cy++) {
			for (int32_t cx = c0.x; cx <= c1.x; cx++) {
				const int64_t ck = chunk_key_i64(cx, cy);
				if (used_chunks_set.insert(ck).second) {
					used_chunks_flat.push_back(cx);
					used_chunks_flat.push_back(cy);
				}
				if (read_chunks.insert(ck).second) {
					auto rit = rails_by_chunk.find(ck);
					if (rit != rails_by_chunk.end()) {
						for (int64_t idx : rit->second) {
							const RailEnd a{ ea_p[idx], ea_d[idx], ea_l[idx] };
							const RailEnd b{ eb_p[idx], eb_d[idx], eb_l[idx] };
							joints[make_joint_key(a.pos, a.layer)].push_back({ rk[idx], a, b, rp[idx] });
							joints[make_joint_key(b.pos, b.layer)].push_back({ rk[idx], b, a, rp[idx] });
						}
					}
				}
			}
		}
		auto jit = joints.find(make_joint_key(at, layer));
		return jit != joints.end() ? &jit->second : nullptr;
	};

	const Vector2 rail_at = p_stop_pos + turn_dir16(Vector2(-2.0f, 0.0f), p_stop_dir);
	const Vector2 front = rail_at + dir_vector16(p_stop_dir);
	const int stop_dir16 = posmod_i(p_stop_dir, 16);

	int64_t cur_key = 0;
	bool found_start = false;
	RailEnd cur_in{};
	RailEnd cur_out{};
	if (const auto *list = query_joined(front, 0)) {
		for (const JointEntry &j : *list) {
			if (j.here.dir == stop_dir16 && (double)j.rail_pos.distance_squared_to(rail_at) < 0.01) {
				cur_key = j.key;
				cur_in = j.here;
				cur_out = j.other;
				found_start = true;
				break;
			}
		}
	}
	if (!found_start) {
		PackedInt32Array uc;
		uc.resize((int64_t)used_chunks_flat.size());
		if (!used_chunks_flat.empty()) {
			std::memcpy(uc.ptrw(), used_chunks_flat.data(), used_chunks_flat.size() * sizeof(int32_t));
		}
		out[sn_centres] = centres;
		out[sn_axes] = axes;
		out[sn_ys] = box_ys;
		out[sn_last] = last_flags;
		out[sn_used_chunks] = uc;
		return out;
	}

	std::vector<Vector2> pts;
	std::vector<double> ys;
	pts.push_back(cur_in.pos);
	ys.push_back(cur_in.layer == 1 ? p_el_y : 0.0);
	const double need = kPitch * (double)p_count;
	double length = 0.0;
	std::unordered_set<int64_t> seen;
	seen.insert(cur_key);

	auto append_piece = [&](const RailEnd &a, const RailEnd &b) -> double {
		const double ya = a.layer == 1 ? p_el_y : 0.0;
		const double yb = b.layer == 1 ? p_el_y : 0.0;
		if (posmod_i(a.dir + 8, 16) == posmod_i(b.dir, 16)) {
			pts.push_back(b.pos);
			ys.push_back(yb);
			return (double)a.pos.distance_to(b.pos);
		}
		const Vector2 ta = -train_vis_rail_vec(a.dir);
		const Vector2 tb = train_vis_rail_vec(b.dir);
		const double chord = (double)a.pos.distance_to(b.pos);
		const double turn = std::abs(angle_to_2d(ta, tb));
		double k = chord / 3.0;
		if (turn > 0.01) {
			const double denom = 2.0 * std::sin(turn / 2.0);
			if (std::abs(denom) > 1e-6) {
				k = chord * (4.0 / 3.0) * std::tan(turn / 4.0) / denom;
			}
		}
		const Vector2 c1 = a.pos + ta * (real_t)k;
		const Vector2 c2 = b.pos - tb * (real_t)k;
		Vector2 prev = a.pos;
		double seg_len = 0.0;
		for (int i = 1; i <= kCurveSteps; i++) {
			const double t = (double)i / (double)kCurveSteps;
			const double u = 1.0 - t;
			const Vector2 p = a.pos * (real_t)(u * u * u) + c1 * (real_t)(3.0 * u * u * t) +
					c2 * (real_t)(3.0 * u * t * t) + b.pos * (real_t)(t * t * t);
			pts.push_back(p);
			ys.push_back(lerp_d(ya, yb, t));
			seg_len += (double)prev.distance_to(p);
			prev = p;
		}
		return seg_len;
	};

	for (int n = 0; n < kMaxRails; n++) {
		length += append_piece(cur_in, cur_out);
		if (length >= need) {
			break;
		}
		const int back = posmod_i(cur_out.dir + 8, 16);
		const JointEntry *best = nullptr;
		double best_turn = 1e30;
		if (const auto *list = query_joined(cur_out.pos, cur_out.layer)) {
			const Vector2 v_out = train_vis_rail_vec(cur_out.dir);
			for (const JointEntry &j : *list) {
				if (j.key == cur_key || j.here.dir != back) {
					continue;
				}
				const double turn = std::abs(angle_to_2d(v_out, train_vis_rail_vec(j.other.dir)));
				if (turn < best_turn - 0.001) {
					best_turn = turn;
					best = &j;
				}
			}
		}
		if (best == nullptr || seen.count(best->key) > 0) {
			break;
		}
		cur_key = best->key;
		seen.insert(cur_key);
		cur_in = best->here;
		cur_out = best->other;
	}

	// _Walker sampling
	size_t wi = 0;
	double ws0 = 0.0;
	auto walk_at = [&](double s, Vector2 &out_pt, double &out_y) {
		while (wi + 1 < pts.size()) {
			const double seg = (double)pts[wi].distance_to(pts[wi + 1]);
			if (s <= ws0 + seg || wi + 2 == pts.size()) {
				const double t = seg > 0.0 ? clamp_d((s - ws0) / seg, 0.0, 1.0) : 0.0;
				out_pt = pts[wi].lerp(pts[wi + 1], (real_t)t);
				out_y = lerp_d(ys[wi], ys[wi + 1], t);
				return;
			}
			ws0 += seg;
			wi++;
		}
		out_pt = pts.back();
		out_y = ys.back();
	};

	for (int i = 0; i < p_count; i++) {
		const double s_front = kFront + kPitch * (double)i;
		const double s_back = s_front + kJoints;
		if (s_back > length + 0.001) {
			break;
		}
		Vector2 fp, bp;
		double fy = 0.0, by = 0.0;
		walk_at(s_front, fp, fy);
		walk_at(s_back, bp, by);
		centres.append((fp + bp) * 0.5f);
		axes.append((fp - bp).normalized());
		box_ys.append((float)((fy + by) * 0.5));
		last_flags.append(i == p_count - 1 ? 1 : 0);
	}

	PackedInt32Array uc;
	uc.resize((int64_t)used_chunks_flat.size());
	if (!used_chunks_flat.empty()) {
		std::memcpy(uc.ptrw(), used_chunks_flat.data(), used_chunks_flat.size() * sizeof(int32_t));
	}
	out[sn_centres] = centres;
	out[sn_axes] = axes;
	out[sn_ys] = box_ys;
	out[sn_last] = last_flags;
	out[sn_used_chunks] = uc;
	return out;
}

// --- WireTool ---

PackedVector3Array PlayerToolsNative::wire_span_tris(const Vector3 &p_a, const Vector3 &p_b,
		double p_sag, double p_half_width) {
	PackedVector3Array out;
	const double length = (double)p_a.distance_to(p_b);
	Vector3 points[13];
	for (int i = 0; i < 13; i++) {
		const double t = (double)i / 12.0;
		Vector3 p = p_a.lerp(p_b, (real_t)t);
		p.y -= (real_t)(4.0 * t * (1.0 - t) * length * p_sag);
		points[i] = p;
	}
	out.resize(12 * 2 * 6);
	Vector3 *w = out.ptrw();
	int64_t idx = 0;
	const Vector3 up_axis(0.0f, 1.0f, 0.0f);
	const real_t hw = (real_t)p_half_width;
	for (int i = 0; i < 12; i++) {
		const Vector3 &p0 = points[i];
		const Vector3 &p1 = points[i + 1];
		const Vector3 along = (p1 - p0).normalized();
		Vector3 side = along.cross(up_axis).normalized() * hw;
		if ((double)side.length() < 0.001) {
			side = Vector3(hw, 0.0f, 0.0f);
		}
		const Vector3 up = along.cross(side).normalized() * hw;
		const Vector3 offs[2] = { side, up };
		for (int o = 0; o < 2; o++) {
			const Vector3 &off = offs[o];
			const Vector3 a = p0 - off;
			const Vector3 b = p0 + off;
			const Vector3 c = p1 + off;
			const Vector3 d = p1 - off;
			w[idx++] = a;
			w[idx++] = b;
			w[idx++] = c;
			w[idx++] = a;
			w[idx++] = c;
			w[idx++] = d;
		}
	}
	return out;
}

PackedVector3Array PlayerToolsNative::wire_ring_tris(const Vector3 &p_center, double p_radius,
		double p_half_width, int p_segments) {
	PackedVector3Array out;
	if (p_segments <= 0) {
		return out;
	}
	out.resize((int64_t)p_segments * 6);
	Vector3 *w = out.ptrw();
	int64_t idx = 0;
	const double r_in = p_radius - p_half_width;
	const double r_out = p_radius + p_half_width;
	for (int i = 0; i < p_segments; i++) {
		const double a0 = kTau * (double)i / (double)p_segments;
		const double a1 = kTau * (double)(i + 1) / (double)p_segments;
		const Vector3 d0((real_t)std::cos(a0), 0.0f, (real_t)std::sin(a0));
		const Vector3 d1((real_t)std::cos(a1), 0.0f, (real_t)std::sin(a1));
		const Vector3 a = p_center + d0 * (real_t)r_in;
		const Vector3 b = p_center + d0 * (real_t)r_out;
		const Vector3 c = p_center + d1 * (real_t)r_out;
		const Vector3 d = p_center + d1 * (real_t)r_in;
		w[idx++] = a;
		w[idx++] = b;
		w[idx++] = c;
		w[idx++] = a;
		w[idx++] = c;
		w[idx++] = d;
	}
	return out;
}

bool PlayerToolsNative::wire_sides_differ(const Vector2 &p_first_pos, const Vector2 &p_second_pos,
		const Vector2 &p_rec_pos, int p_rec_dir) {
	const double yaw = -((double)p_rec_dir / 16.0 * kTau);
	const Vector2 forward((real_t)std::sin(yaw), (real_t)(-std::cos(yaw)));
	const double a = (double)(p_first_pos - p_rec_pos).dot(forward);
	const double b = (double)(p_second_pos - p_rec_pos).dot(forward);
	return (a > 0.0) != (b > 0.0);
}

bool PlayerToolsNative::wire_reach_ok(const Vector2 &p_a_pos, const Vector2 &p_b_pos, double p_limit, double p_slack) {
	if (p_limit <= 0.0) {
		return true;
	}
	return (double)p_a_pos.distance_to(p_b_pos) <= p_limit + 0.01 + p_slack;
}

// --- ResourceHints ---

PackedInt32Array PlayerToolsNative::resource_filter_in(const PackedVector2Array &p_positions,
		const Vector2 &p_pos, double p_r) {
	PackedInt32Array out;
	const int64_t n = p_positions.size();
	const Vector2 *pos = p_positions.ptr();
	for (int64_t i = 0; i < n; i++) {
		if (std::abs((double)pos[i].x - (double)p_pos.x) <= p_r &&
				std::abs((double)pos[i].y - (double)p_pos.y) <= p_r) {
			out.append((int32_t)i);
		}
	}
	return out;
}

bool PlayerToolsNative::pipe_points_at(const Vector2 &p_rec_pos, int p_rec_dir, const PackedVector2Array &p_offsets,
		const PackedInt32Array &p_dirs, const PackedByteArray &p_flows, bool p_use_fc,
		bool p_has_fo, bool p_crafter, int p_fa, bool p_outputs_only, const Vector2i &p_tile) {
	if (p_use_fc) {
		const int64_t n = std::min(p_offsets.size(), p_dirs.size());
		const Vector2 *offs = p_offsets.ptr();
		const int32_t *dirs = p_dirs.ptr();
		for (int64_t i = 0; i < n; i++) {
			const Vector2 at = p_rec_pos + offs[i] + dir_vector16(dirs[i]);
			if ((int32_t)std::floor((double)at.x) == p_tile.x && (int32_t)std::floor((double)at.y) == p_tile.y) {
				return true;
			}
		}
		return false;
	}
	if (p_has_fo && !p_outputs_only && !(p_crafter && p_fa != 0)) {
		return false;
	}
	const int64_t n = std::min({ p_offsets.size(), p_dirs.size(), p_flows.size() });
	const Vector2 *offs = p_offsets.ptr();
	const int32_t *dirs = p_dirs.ptr();
	const uint8_t *flows = p_flows.ptr();
	for (int64_t i = 0; i < n; i++) {
		if (p_crafter && p_has_fo) {
			const uint8_t fl = flows[i]; // 0='i', 1='o', 2='b'
			const bool ok = (fl == 0 && (p_fa & 1) != 0) || (fl == 1 && (p_fa & 2) != 0) || (fl == 2 && p_fa != 0);
			if (!ok) {
				continue;
			}
		}
		const Vector2 at = p_rec_pos + turn_dir16(offs[i], p_rec_dir) + dir_vector16(dirs[i] + p_rec_dir);
		if ((int32_t)std::floor((double)at.x) == p_tile.x && (int32_t)std::floor((double)at.y) == p_tile.y) {
			return true;
		}
	}
	return false;
}

// --- FluidMix ---

namespace {

// A connection: the tile of the piece it is on and the tile beyond it.
struct FluidJoint {
	Vector2i own;
	Vector2i next;
};

const Vector2i kSides[4] = { Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0) };

Vector2i tile_at(const Vector2 &p_at) {
	return Vector2i((int32_t)std::floor(p_at.x), (int32_t)std::floor(p_at.y));
}

// A storage tank's connections (`eprops` x.fj, for one facing north).
std::vector<FluidJoint> tank_joints(const Dictionary &p_eprops, int p_proto_id, const Vector2 &p_pos, int p_dir, bool p_mirrored) {
	std::vector<FluidJoint> out;
	const Dictionary props = p_eprops.get(p_proto_id, Dictionary());
	const Dictionary x = props.get("x", Dictionary());
	const Array joins = x.get("fj", Array());
	for (int64_t i = 0; i < joins.size(); i++) {
		const Array c = joins[i];
		if (c.size() < 3) {
			continue;
		}
		Vector2 at((float)(double)c[0], (float)(double)c[1]);
		int way = (int)c[2];
		if (p_mirrored) {
			at.x = -at.x;
			way = 16 - way;
		}
		const Vector2i own = tile_at(p_pos + turn_dir16(at, p_dir));
		out.push_back({ own, own + Vector2i(dir_vector16(way + p_dir).round()) });
	}
	return out;
}

} // namespace

PackedStringArray PlayerToolsNative::fluid_mix(Object *p_world, const Dictionary &p_fluids, const Dictionary &p_eprops,
		const String &p_type, int p_proto_id, const Vector2 &p_pos, int p_dir, bool p_mirrored, Object *p_partner) {
	PackedStringArray found;
	if (p_world == nullptr) {
		return found;
	}
	const auto add_fluid_of = [&](Object *p_rec) {
		const Array boxes = p_fluids.get(p_rec->get("unit"), Array());
		for (int64_t i = 0; i < boxes.size(); i++) {
			const Dictionary box = boxes[i];
			const String fluid = box.get("fluid", "");
			if (!fluid.is_empty() && !found.has(fluid)) {
				found.push_back(fluid);
			}
		}
	};

	std::vector<FluidJoint> joints;
	const Vector2i tile = tile_at(p_pos);
	if (p_type == "storage-tank") {
		joints = tank_joints(p_eprops, p_proto_id, p_pos, p_dir, p_mirrored);
	} else if (p_type == "pipe-to-ground") {
		joints.push_back({ tile, tile + kSides[(p_dir >> 2) & 3] });
		if (p_partner != nullptr) {
			add_fluid_of(p_partner);
		}
	} else {
		for (const Vector2i &side : kSides) {
			joints.push_back({ tile, tile + side });
		}
	}

	Object *protos = p_world->get("protos");
	if (protos == nullptr) {
		return found;
	}
	for (const FluidJoint &j : joints) {
		Variant rec_var = p_world->call("pipe_at", j.next);
		Object *rec = rec_var;
		if (rec == nullptr) {
			rec_var = p_world->call("pick", Vector2(j.next) + Vector2(0.5f, 0.5f));
			rec = rec_var;
		}
		if (rec == nullptr) {
			continue;
		}
		const Dictionary extra = rec->get("extra");
		const int proto_id = (int)rec->get("proto_id");
		const Variant proto_var = protos->call("entity", proto_id);
		Object *proto = proto_var;
		if (proto == nullptr || extra.has("gh")) {
			continue;
		}
		const String type = proto->get("type");
		const int dir = (int)rec->get("dir");
		bool joins = type == "pipe" || type == "infinity-pipe";
		if (type == "pipe-to-ground") {
			joins = j.next + kSides[(dir >> 2) & 3] == j.own;
		} else if (type == "storage-tank") {
			for (const FluidJoint &back : tank_joints(p_eprops, proto_id, rec->get("pos"), dir, extra.has("mi"))) {
				joins = joins || (back.own == j.next && back.next == j.own);
			}
		}
		if (joins) {
			add_fluid_of(rec);
		}
	}
	return found;
}

// --- StockCouple ---

PackedVector2Array PlayerToolsNative::stock_couplings(const Vector2 &p_pos, int p_dir, const PackedVector2Array &p_centres,
		const PackedFloat32Array &p_yaws, double p_joints, double p_pitch, double p_nearer, double p_further) {
	const Vector2 axis = dir_vector16(p_dir);
	const int64_t n = std::min(p_centres.size(), p_yaws.size());
	int64_t nearest[2] = { -1, -1 }; // in front, behind
	double distance[2] = { p_pitch + p_further, p_pitch + p_further };
	for (int64_t i = 0; i < n; i++) {
		const Vector2 to = p_centres[i] - p_pos;
		const Vector2 facing(-std::sin(p_yaws[i]), -std::cos(p_yaws[i]));
		if (std::abs(to.cross(axis)) > 0.5 || std::abs(facing.dot(axis)) < 0.99) {
			continue; // on another track, or turned another way
		}
		const double along = to.dot(axis);
		if (std::abs(along) < p_pitch - p_nearer) {
			return PackedVector2Array(); // in the way
		}
		const int side = along > 0.0 ? 0 : 1;
		if (std::abs(along) < distance[side]) {
			distance[side] = std::abs(along);
			nearest[side] = i;
		}
	}
	PackedVector2Array out;
	for (int side = 0; side < 2; side++) {
		if (nearest[side] >= 0) {
			const Vector2 half = axis * (float)((side == 0 ? 0.5 : -0.5) * p_joints);
			out.push_back(p_pos + half);
			out.push_back(p_centres[nearest[side]] - half);
		}
	}
	return out;
}

// --- SpiderRemote ---

PackedInt32Array PlayerToolsNative::spiders_in_rect(const PackedVector2Array &p_positions,
		const PackedVector2Array &p_half_sizes, const PackedInt32Array &p_units, const Rect2 &p_rect) {
	PackedInt32Array out;
	const int64_t n = std::min({ p_positions.size(), p_half_sizes.size(), p_units.size() });
	const Vector2 *pos = p_positions.ptr();
	const Vector2 *half = p_half_sizes.ptr();
	const int32_t *units = p_units.ptr();
	for (int64_t i = 0; i < n; i++) {
		const Rect2 r(pos[i] - half[i], half[i] * 2.0f);
		if (r.intersects(p_rect, true)) {
			out.append(units[i]);
		}
	}
	return out;
}

int PlayerToolsNative::spider_patrol_from(const PackedVector2Array &p_points, const PackedInt32Array &p_counts,
		const Vector2 &p_to, double p_snap) {
	int best = 0;
	double best_d = p_snap * p_snap;
	const Vector2 *pts = p_points.ptr();
	const int32_t *cnt = p_counts.ptr();
	const int64_t n_pts = p_points.size();
	const int64_t n_spiders = p_counts.size();
	int64_t off = 0;
	for (int64_t si = 0; si < n_spiders; si++) {
		const int64_t c = cnt[si];
		if (c <= 0) {
			continue;
		}
		const int64_t avail = std::min(c, n_pts - off);
		for (int64_t k = 0; k < avail - 1; k++) {
			const double d = (double)pts[off + k].distance_squared_to(p_to);
			if (d <= best_d) {
				best_d = d;
				best = (int)(k + 1);
			}
		}
		off += c;
		if (off >= n_pts) {
			break;
		}
	}
	return best;
}

// --- TileBrush ---

TypedArray<Vector2i> PlayerToolsNative::tile_brush_coords(const Vector2 &p_at, int p_n) {
	TypedArray<Vector2i> out;
	if (p_n <= 0) {
		return out;
	}
	int32_t x0 = 0;
	int32_t y0 = 0;
	if (p_n % 2 == 1) {
		x0 = (int32_t)std::floor((double)p_at.x) - (p_n - 1) / 2;
		y0 = (int32_t)std::floor((double)p_at.y) - (p_n - 1) / 2;
	} else {
		x0 = (int32_t)std::floor((double)p_at.x + 0.5) - p_n / 2;
		y0 = (int32_t)std::floor((double)p_at.y + 0.5) - p_n / 2;
	}
	out.resize((int64_t)p_n * p_n);
	int64_t idx = 0;
	for (int dy = 0; dy < p_n; dy++) {
		for (int dx = 0; dx < p_n; dx++) {
			out[idx++] = Vector2i(x0 + dx, y0 + dy);
		}
	}
	return out;
}

PackedInt32Array PlayerToolsNative::tile_brush_eval(const Vector2 &p_at, int p_n, const PackedInt32Array &p_tile_ids,
		const PackedByteArray &p_is_want, const PackedByteArray &p_is_on, const Vector2 &p_reach_from,
		double p_max_reach, bool p_ghost_mode) {
	PackedInt32Array out;
	if (p_n <= 0) {
		return out;
	}
	int32_t x0 = 0;
	int32_t y0 = 0;
	if (p_n % 2 == 1) {
		x0 = (int32_t)std::floor((double)p_at.x) - (p_n - 1) / 2;
		y0 = (int32_t)std::floor((double)p_at.y) - (p_n - 1) / 2;
	} else {
		x0 = (int32_t)std::floor((double)p_at.x + 0.5) - p_n / 2;
		y0 = (int32_t)std::floor((double)p_at.y + 0.5) - p_n / 2;
	}
	const int64_t total = (int64_t)p_n * p_n;
	const int64_t n = std::min({ total, p_tile_ids.size(), p_is_want.size(), p_is_on.size() });
	out.resize(n);
	int32_t *w = out.ptrw();
	const int32_t *ids = p_tile_ids.ptr();
	const uint8_t *want = p_is_want.ptr();
	const uint8_t *on = p_is_on.ptr();
	// 0 = "", 1 = "ok", 2 = "bad", 3 = "ghost"
	for (int64_t i = 0; i < n; i++) {
		const int32_t tx = x0 + (int32_t)(i % p_n);
		const int32_t ty = y0 + (int32_t)(i / p_n);
		if (ids[i] >= 0 && want[i] != 0) {
			w[i] = 0;
		} else if (ids[i] >= 0 && on[i] == 0) {
			w[i] = 2;
		} else if (p_ghost_mode) {
			w[i] = 3;
		} else if (!in_reach(p_reach_from, Vector2((real_t)(tx + 0.5), (real_t)(ty + 0.5)), Vector2i(1, 1), p_max_reach)) {
			w[i] = 2;
		} else {
			w[i] = 1;
		}
	}
	return out;
}

// --- CapsuleAim ---

bool PlayerToolsNative::capsule_in_range(const Vector2 &p_avatar_pos, const Vector2 &p_at, double p_range,
		bool p_use_on_self) {
	if (p_use_on_self || p_range <= 0.0) {
		return true;
	}
	return (double)p_avatar_pos.distance_to(p_at) <= p_range + 0.5;
}

PackedVector3Array PlayerToolsNative::capsule_ring_verts(const Vector2 &p_center, double p_radius,
		double p_y, int p_segments) {
	PackedVector3Array out;
	if (p_segments <= 0) {
		return out;
	}
	out.resize((int64_t)p_segments * 2);
	Vector3 *w = out.ptrw();
	const real_t y = (real_t)p_y;
	for (int i = 0; i < p_segments; i++) {
		const double a = kTau * (double)i / (double)p_segments;
		const double b = kTau * (double)(i + 1) / (double)p_segments;
		w[i * 2] = Vector3((real_t)((double)p_center.x + std::cos(a) * p_radius), y,
				(real_t)((double)p_center.y + std::sin(a) * p_radius));
		w[i * 2 + 1] = Vector3((real_t)((double)p_center.x + std::cos(b) * p_radius), y,
				(real_t)((double)p_center.y + std::sin(b) * p_radius));
	}
	return out;
}

// --- DropLane ---

Vector2 PlayerToolsNative::drop_lane_turn(const Vector2 &p_v, int p_dir) {
	return turn_dir16(p_v, p_dir);
}

Vector2 PlayerToolsNative::drop_lane_drop_at(int p_kind, const Vector2 &p_vec, const Vector2 &p_pos,
		int p_dir, bool p_mirrored) {
	// p_kind: 0 = inserter, 1 = mining-drill
	if (p_kind == 0) {
		return p_pos + turn_dir16(p_vec, p_dir);
	}
	if (p_kind == 1 && p_vec != Vector2()) {
		Vector2 v = p_vec;
		if (p_mirrored) {
			v.x = -v.x;
		}
		return p_pos + turn_dir16(v, p_dir);
	}
	return Vector2(1e30f, 1e30f);
}

Vector2 PlayerToolsNative::drop_lane_shift(const Vector2 &p_drop, const PackedVector2Array &p_belt_pos,
		const PackedInt32Array &p_belt_dir, bool p_mirrored) {
	static constexpr double kShift = 0.25;
	static constexpr double kTie = 1.0 / 512.0;
	const int64_t n = std::min(p_belt_pos.size(), p_belt_dir.size());
	const Vector2 *bpos = p_belt_pos.ptr();
	const int32_t *bdir = p_belt_dir.ptr();
	for (int64_t i = 0; i < n; i++) {
		const Vector2 fwd = dir_vector16(bdir[i]);
		const Vector2 right(-fwd.y, fwd.x);
		const Vector2 mid((real_t)(std::floor((double)bpos[i].x) + 0.5),
				(real_t)(std::floor((double)bpos[i].y) + 0.5));
		if (std::abs((double)(p_drop - mid).dot(right)) > kTie) {
			return Vector2();
		}
		return right * (real_t)(p_mirrored ? -kShift : kShift);
	}
	return Vector2();
}

// --- PoleCoverage & CursorOverlay rect algebra ---

Array PlayerToolsNative::union_rects(const Array &p_rects) {
	Array out;
	const int64_t n = p_rects.size();
	if (n == 0) {
		return out;
	}
	std::vector<Rect2> rects;
	rects.reserve((size_t)n);
	std::vector<double> ys;
	ys.reserve((size_t)n * 2);
	for (int64_t i = 0; i < n; i++) {
		const Rect2 r = p_rects[i];
		rects.push_back(r);
		ys.push_back((double)r.position.y);
		ys.push_back((double)r.position.y + (double)r.size.y);
	}
	std::sort(ys.begin(), ys.end());
	ys.erase(std::unique(ys.begin(), ys.end()), ys.end());
	std::sort(rects.begin(), rects.end(), [](const Rect2 &a, const Rect2 &b) {
		return a.position.y < b.position.y;
	});

	std::vector<Rect2> out_vec;
	struct OpenSpan {
		double x0;
		double x1;
		size_t idx;
	};
	std::vector<OpenSpan> open;
	std::vector<Rect2> active;
	size_t next = 0;
	for (size_t i = 0; i + 1 < ys.size(); i++) {
		const double y0 = ys[i];
		const double y1 = ys[i + 1];
		while (next < rects.size() && (double)rects[next].position.y <= y0) {
			active.push_back(rects[next]);
			next++;
		}
		std::vector<std::pair<double, double>> spans;
		std::vector<Rect2> still;
		for (const Rect2 &r : active) {
			const double rend = (double)r.position.y + (double)r.size.y;
			if (rend > y0) {
				still.push_back(r);
				spans.emplace_back((double)r.position.x, (double)r.position.x + (double)r.size.x);
			}
		}
		active.swap(still);
		std::vector<OpenSpan> now;
		for (const auto &s : merge_spans(spans)) {
			size_t found_idx = SIZE_MAX;
			for (const OpenSpan &op : open) {
				if (op.x0 == s.first && op.x1 == s.second) {
					found_idx = op.idx;
					break;
				}
			}
			if (found_idx != SIZE_MAX) {
				out_vec[found_idx].size.y = (real_t)(y1 - (double)out_vec[found_idx].position.y);
				now.push_back({ s.first, s.second, found_idx });
			} else {
				const size_t idx = out_vec.size();
				out_vec.emplace_back((real_t)s.first, (real_t)y0, (real_t)(s.second - s.first), (real_t)(y1 - y0));
				now.push_back({ s.first, s.second, idx });
			}
		}
		open.swap(now);
	}
	out.resize((int64_t)out_vec.size());
	for (size_t i = 0; i < out_vec.size(); i++) {
		out[(int64_t)i] = out_vec[i];
	}
	return out;
}

Array PlayerToolsNative::minus_rects(const Rect2 &p_rect, const Array &p_holes) {
	Array out;
	std::vector<Rect2> clipped;
	const int64_t nh = p_holes.size();
	for (int64_t i = 0; i < nh; i++) {
		const Rect2 inter = p_rect.intersection((Rect2)p_holes[i]);
		if (inter.has_area()) {
			clipped.push_back(inter);
		}
	}
	if (clipped.empty()) {
		out.append(p_rect);
		return out;
	}
	std::vector<double> ys;
	ys.reserve(clipped.size() * 2 + 2);
	ys.push_back((double)p_rect.position.y);
	ys.push_back((double)p_rect.position.y + (double)p_rect.size.y);
	for (const Rect2 &c : clipped) {
		ys.push_back((double)c.position.y);
		ys.push_back((double)c.position.y + (double)c.size.y);
	}
	std::sort(ys.begin(), ys.end());
	ys.erase(std::unique(ys.begin(), ys.end()), ys.end());
	const double r_end_x = (double)p_rect.position.x + (double)p_rect.size.x;
	for (size_t i = 0; i + 1 < ys.size(); i++) {
		const double y0 = ys[i];
		const double y1 = ys[i + 1];
		std::vector<std::pair<double, double>> spans;
		for (const Rect2 &c : clipped) {
			if ((double)c.position.y <= y0 && (double)c.position.y + (double)c.size.y >= y1) {
				spans.emplace_back((double)c.position.x, (double)c.position.x + (double)c.size.x);
			}
		}
		double x = (double)p_rect.position.x;
		for (const auto &s : merge_spans(spans)) {
			if (s.first > x) {
				out.append(Rect2((real_t)x, (real_t)y0, (real_t)(s.first - x), (real_t)(y1 - y0)));
			}
			x = std::max(x, s.second);
		}
		if (x < r_end_x) {
			out.append(Rect2((real_t)x, (real_t)y0, (real_t)(r_end_x - x), (real_t)(y1 - y0)));
		}
	}
	return out;
}

Array PlayerToolsNative::pole_coverage_areas(const PackedVector2Array &p_positions,
		const PackedFloat32Array &p_supplies) {
	Array out;
	const int64_t n = std::min(p_positions.size(), p_supplies.size());
	const Vector2 *pos = p_positions.ptr();
	const float *sup = p_supplies.ptr();
	for (int64_t i = 0; i < n; i++) {
		const real_t s = sup[i];
		if (s > 0.0f) {
			out.append(Rect2(pos[i] - Vector2(s, s), Vector2(s * 2.0f, s * 2.0f)));
		}
	}
	return out;
}

// --- CharacterGltf separable bone-pose / anim-state math ---

Dictionary PlayerToolsNative::gltf_step_math(double p_delta, double p_distance, bool p_running, bool p_mining,
		bool p_aiming, bool p_firing, bool p_dead, double p_speed, double p_combat, double p_fire_timer,
		double p_fall, double p_run_phase, int p_footfalls, bool p_right_foot) const {
	static constexpr double kCombatSeconds = 10.0;
	static constexpr double kFallSeconds = 0.7;
	static constexpr double kRunLoop = 22.0 * 0.13 / 0.6;
	static constexpr double kRunSpeed = 0.15 * 60.0;
	static constexpr double kMineLoop = 26.0 / (0.9 * 60.0);

	const double dt = std::max(p_delta, 0.0001);
	const double ks = 1.0 - std::exp(-dt * 10.0);
	const double speed = p_speed + (clamp_d(p_distance / dt, -90.0, 90.0) - p_speed) * ks;
	const double combat = (p_aiming || p_firing) ? kCombatSeconds : std::max(0.0, p_combat - p_delta);
	const double fire_timer = std::max(0.0, p_fire_timer - p_delta);
	const double fall = move_toward_d(p_fall, p_dead ? 1.0 : 0.0, p_dead ? (p_delta / kFallSeconds) : (p_delta * 2.0));

	double root_rot_x = 0.0;
	Vector3 root_pos;
	if (fall > 0.0) {
		const double f = fall * fall;
		root_rot_x = 1.42 * f;
		root_pos = Vector3(0.0f, (real_t)(0.32 * f), (real_t)(0.18 * f));
	}

	double run_phase = p_run_phase;
	int footfalls = p_footfalls;
	bool right_foot = p_right_foot;
	double stride = run_phase / kTau;
	bool hold_pickaxe = false;
	bool hold_pistol = false;
	// 0=idle, 1=Mining, 2=Pistol Movement, 3=Movement_Forwards, 4=Pistol_Fire, 5=Pistol_Aim
	int anim_choice = 0;
	double anim_rate = 1.0;

	if (!p_dead) {
		if (p_mining && !p_running && !p_aiming) {
			hold_pickaxe = true;
			anim_choice = 1;
			anim_rate = 0.5 / kMineLoop;
		} else if (p_running) {
			const double turn = p_distance / kRunLoop * kTau;
			const int half = (int)std::floor(run_phase / kPi);
			run_phase = fposmod_d(run_phase + turn, kTau);
			const int now_half = (int)std::floor(run_phase / kPi);
			if (now_half != half) {
				footfalls += 1;
				right_foot = (turn > 0.0 ? now_half : half) == 0;
			}
			stride = run_phase / kTau;
			double rate = clamp_d(std::abs(speed) / kRunSpeed, 0.35, 2.2);
			if (speed < -0.5) {
				rate = -rate;
			}
			anim_rate = rate;
			if (p_aiming || combat > 0.0) {
				hold_pistol = true;
				anim_choice = 2;
			} else {
				anim_choice = 3;
			}
		} else if (p_aiming || p_firing || fire_timer > 0.0) {
			hold_pistol = true;
			anim_choice = fire_timer > 0.0 ? 4 : 5;
		} else if (combat > 0.0) {
			hold_pistol = true;
			anim_choice = 5;
		}
	}

	Dictionary out;
	out[sn_speed] = speed;
	out[sn_combat] = combat;
	out[sn_fire_timer] = fire_timer;
	out[sn_fall] = fall;
	out[sn_root_rot_x] = root_rot_x;
	out[sn_root_pos] = root_pos;
	out[sn_run_phase] = run_phase;
	out[sn_footfalls] = footfalls;
	out[sn_right_foot] = right_foot;
	out[sn_stride] = stride;
	out[sn_hold_pickaxe] = hold_pickaxe;
	out[sn_hold_pistol] = hold_pistol;
	out[sn_anim_choice] = anim_choice;
	out[sn_anim_rate] = anim_rate;
	return out;
}

Transform3D PlayerToolsNative::gltf_compose_point_frame(const Transform3D &p_skel_local,
		const Transform3D &p_bone_global_pose, const Basis &p_basis, const Vector3 &p_offset) {
	return p_skel_local * p_bone_global_pose * Transform3D(p_basis, p_offset);
}

Transform3D PlayerToolsNative::gltf_local_xform_chain(const Array &p_transforms) {
	Transform3D xf;
	const int64_t n = p_transforms.size();
	for (int64_t i = 0; i < n; i++) {
		if (p_transforms[i].get_type() == Variant::TRANSFORM3D) {
			xf = ((Transform3D)p_transforms[i]) * xf;
		}
	}
	return xf;
}

int64_t PlayerToolsNative::gltf_check_glb_header(const PackedByteArray &p_bytes, int64_t p_file_len) {
	if (p_file_len < 20 || p_bytes.size() < 20) {
		return -1;
	}
	const uint8_t *b = p_bytes.ptr();
	auto read_u32 = [&](int off) -> uint32_t {
		return (uint32_t)b[off] | ((uint32_t)b[off + 1] << 8) | ((uint32_t)b[off + 2] << 16) | ((uint32_t)b[off + 3] << 24);
	};
	const uint32_t magic = read_u32(0);
	if (magic != 0x46546C67U) {
		return -1;
	}
	const uint32_t chunk_len = read_u32(12);
	const uint32_t chunk_type = read_u32(16);
	if (chunk_type != 0x4E4F534AU || chunk_len == 0 || (int64_t)chunk_len > p_file_len - 20) {
		return -1;
	}
	return (int64_t)chunk_len;
}

void PlayerToolsNative::_bind_methods() {
	// Highlight key hashing
	ClassDB::bind_method(D_METHOD("highlight_hash_reset"), &PlayerToolsNative::highlight_hash_reset);
	ClassDB::bind_method(D_METHOD("highlight_hash_int", "v"), &PlayerToolsNative::highlight_hash_int);
	ClassDB::bind_method(D_METHOD("highlight_hash_float", "v"), &PlayerToolsNative::highlight_hash_float);
	ClassDB::bind_method(D_METHOD("highlight_hash_vec2", "v"), &PlayerToolsNative::highlight_hash_vec2);
	ClassDB::bind_method(D_METHOD("highlight_hash_str", "s"), &PlayerToolsNative::highlight_hash_str);
	ClassDB::bind_method(D_METHOD("highlight_hash_ints", "arr"), &PlayerToolsNative::highlight_hash_ints);
	ClassDB::bind_method(D_METHOD("highlight_hash_commit"), &PlayerToolsNative::highlight_hash_commit);
	ClassDB::bind_method(D_METHOD("highlight_hash_invalidate"), &PlayerToolsNative::highlight_hash_invalidate);

	// Picking & spatial helpers
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("yaw_direction", "yaw"), &PlayerToolsNative::yaw_direction);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("snap_coord", "v", "size"), &PlayerToolsNative::snap_coord);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("snap_pos", "at", "size", "straight_rail"), &PlayerToolsNative::snap_pos);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("wire_coord", "v", "wire_floor"), &PlayerToolsNative::wire_coord);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("in_reach", "char_pos", "pos", "size", "build_reach"), &PlayerToolsNative::in_reach);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("build_point_offset", "at", "normal", "tile_size", "build_dir", "ground"),
			&PlayerToolsNative::build_point_offset);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("paste_centre_at", "at", "first_offset", "first_tile_size", "first_dir", "turn"),
			&PlayerToolsNative::paste_centre_at);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("effective_build_dir", "type_kind", "build_dir", "is_rail_attachment",
									 "non_rotatable", "vt_eligible", "has_fo"),
			&PlayerToolsNative::effective_build_dir);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("hover_motion_fast", "dt_s", "cam_dir", "last_cam_dir", "screen",
									 "last_screen", "focus_now", "last_focus", "aims_center"),
			&PlayerToolsNative::hover_motion_fast);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("nearest_entity_unit", "positions", "units", "here"),
			&PlayerToolsNative::nearest_entity_unit);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("rolling_stock_spot", "positions", "dirs", "at", "dir", "search_radius"),
			&PlayerToolsNative::rolling_stock_spot);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("nearest_poles", "positions", "wires", "pos", "held_wire", "max_count"),
			&PlayerToolsNative::nearest_poles);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("walk_input_encode", "input", "cam_right", "cam_forward"),
			&PlayerToolsNative::walk_input_encode);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("selection_touches", "box", "area"), &PlayerToolsNative::selection_touches);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("box_rect", "a", "b", "pos", "dir"), &PlayerToolsNative::box_rect);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("selection_rect", "sel_min", "sel_max", "pos", "dir"),
			&PlayerToolsNative::selection_rect);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("held_build_area", "pos", "size", "tile_size", "has_cb", "cb_min", "cb_max"),
			&PlayerToolsNative::held_build_area);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("check_rects_intersect", "area", "positions", "dirs", "has_cb",
									 "cb_min", "cb_max", "sel_min", "sel_max"),
			&PlayerToolsNative::check_rects_intersect);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("filter_selection_rects", "sel_min", "sel_max", "positions",
									 "dirs", "area", "limit"),
			&PlayerToolsNative::filter_selection_rects);

	// TrainVis
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("train_vis_rail_vec", "dir"), &PlayerToolsNative::train_vis_rail_vec);
	ClassDB::bind_method(D_METHOD("train_vis_boxes", "end_a_pos", "end_a_dir", "end_a_layer", "end_b_pos", "end_b_dir",
								 "end_b_layer", "rail_pos", "rail_keys", "stop_pos", "stop_dir", "count", "el_y"),
			&PlayerToolsNative::train_vis_boxes);

	// WireTool
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("wire_span_tris", "a", "b", "sag", "half_width"),
			&PlayerToolsNative::wire_span_tris);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("wire_ring_tris", "center", "radius", "half_width", "segments"),
			&PlayerToolsNative::wire_ring_tris);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("wire_sides_differ", "first_pos", "second_pos", "rec_pos", "rec_dir"),
			&PlayerToolsNative::wire_sides_differ);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("wire_reach_ok", "a_pos", "b_pos", "limit", "slack"),
			&PlayerToolsNative::wire_reach_ok);

	// ResourceHints
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("resource_filter_in", "positions", "pos", "r"),
			&PlayerToolsNative::resource_filter_in);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("pipe_points_at", "rec_pos", "rec_dir", "offsets", "dirs",
									 "flows", "use_fc", "has_fo", "crafter", "fa", "outputs_only", "tile"),
			&PlayerToolsNative::pipe_points_at);

	// FluidMix
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("fluid_mix", "world", "fluids", "eprops", "type", "proto_id",
									 "pos", "dir", "mirrored", "partner"),
			&PlayerToolsNative::fluid_mix);

	// StockCouple
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("stock_couplings", "pos", "dir", "centres", "yaws", "joints",
									 "pitch", "nearer", "further"),
			&PlayerToolsNative::stock_couplings);

	// SpiderRemote
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("spiders_in_rect", "positions", "half_sizes", "units", "rect"),
			&PlayerToolsNative::spiders_in_rect);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("spider_patrol_from", "points", "counts", "to", "snap"),
			&PlayerToolsNative::spider_patrol_from);

	// TileBrush
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("tile_brush_coords", "at", "n"), &PlayerToolsNative::tile_brush_coords);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("tile_brush_eval", "at", "n", "tile_ids", "is_want", "is_on",
									 "reach_from", "max_reach", "ghost_mode"),
			&PlayerToolsNative::tile_brush_eval);

	// CapsuleAim
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("capsule_in_range", "avatar_pos", "at", "range", "use_on_self"),
			&PlayerToolsNative::capsule_in_range);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("capsule_ring_verts", "center", "radius", "y", "segments"),
			&PlayerToolsNative::capsule_ring_verts);

	// DropLane
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("drop_lane_turn", "v", "dir"), &PlayerToolsNative::drop_lane_turn);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("drop_lane_drop_at", "kind", "vec", "pos", "dir", "mirrored"),
			&PlayerToolsNative::drop_lane_drop_at);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("drop_lane_shift", "drop", "belt_pos", "belt_dir", "mirrored"),
			&PlayerToolsNative::drop_lane_shift);

	// PoleCoverage / CursorOverlay
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("union_rects", "rects"), &PlayerToolsNative::union_rects);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("minus_rects", "rect", "holes"), &PlayerToolsNative::minus_rects);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("pole_coverage_areas", "positions", "supplies"),
			&PlayerToolsNative::pole_coverage_areas);

	// CharacterGltf
	ClassDB::bind_method(D_METHOD("gltf_step_math", "delta", "distance", "running", "mining", "aiming", "firing",
								 "dead", "speed", "combat", "fire_timer", "fall", "run_phase", "footfalls", "right_foot"),
			&PlayerToolsNative::gltf_step_math);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("gltf_compose_point_frame", "skel_local", "bone_global_pose",
									 "basis", "offset"),
			&PlayerToolsNative::gltf_compose_point_frame);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("gltf_local_xform_chain", "transforms"),
			&PlayerToolsNative::gltf_local_xform_chain);
	ClassDB::bind_static_method("PlayerToolsNative", D_METHOD("gltf_check_glb_header", "bytes", "file_len"),
			&PlayerToolsNative::gltf_check_glb_header);
}
