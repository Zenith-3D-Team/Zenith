// SPDX-License-Identifier: GPL-3.0-or-later
#include "rail_planner_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <queue>
#include <utility>

namespace godot {

namespace {

constexpr double kTau = 6.28318530717958647692;
constexpr double kHalfWidth = 0.7;
constexpr int kMaxCachedPieces = 200000;
// rail-ramp: 16 tiles from end to end, laid in quarter turns.
constexpr int kRampLength = 16;
// Track before the ramp costs this much more, so that of equal ways the one with the ramp first is taken.
constexpr double kBeforeRampCost = 1.02;

static inline uint64_t pack_state_key(int p_x, int p_y, int p_dir) {
	return (static_cast<uint64_t>(static_cast<uint32_t>(p_x) & 0x3FFFFFFFu) << 34)
		| (static_cast<uint64_t>(static_cast<uint32_t>(p_y) & 0x3FFFFFFFu) << 4)
		| static_cast<uint64_t>(p_dir & 0xF);
}

static inline uint64_t pack_piece_key(int p_x, int p_y, int p_dir, int p_idx) {
	return (static_cast<uint64_t>(static_cast<uint32_t>(p_x) & 0xFFFFFFFu) << 36)
		| (static_cast<uint64_t>(static_cast<uint32_t>(p_y) & 0xFFFFFFFu) << 8)
		| (static_cast<uint64_t>(p_dir & 0xF) << 4)
		| static_cast<uint64_t>(p_idx & 0xF);
}

static inline uint64_t pack_layer_key(int p_x, int p_y, int p_dir, bool p_ramped) {
	return (static_cast<uint64_t>(static_cast<uint32_t>(p_x) & 0xFFFFFFFu) << 36)
		| (static_cast<uint64_t>(static_cast<uint32_t>(p_y) & 0xFFFFFFFu) << 8)
		| (static_cast<uint64_t>(p_dir & 0xF) << 1)
		| static_cast<uint64_t>(p_ramped ? 1 : 0);
}

static inline int64_t pack_chunk_key(int32_t p_cx, int32_t p_cy) {
	return (static_cast<int64_t>(p_cx) << 32) | static_cast<uint32_t>(p_cy);
}

static inline int32_t floor_div32(int p_v) {
	return (p_v >= 0) ? (p_v >> 5) : -(((-p_v) + 31) >> 5);
}

static inline double dist2d(int p_x, int p_y, double p_gx, double p_gy) {
	const double dx = p_gx - static_cast<double>(p_x);
	const double dy = p_gy - static_cast<double>(p_y);
	return std::sqrt(dx * dx + dy * dy);
}

// How many of the 16 directions lie between two.
static inline int turn_between(int p_a, int p_b) {
	const int d = (p_a - p_b) & 15;
	return std::min(d, 16 - d);
}

static std::vector<Vector2i> compute_piece_tiles(int p_dir, int p_goal_dir, int p_goal_dx, int p_goal_dy) {
	const double bx = static_cast<double>(p_goal_dx);
	const double by = static_cast<double>(p_goal_dy);
	const double length = std::sqrt(bx * bx + by * by);
	const double a0 = static_cast<double>(p_dir) * kTau / 16.0;
	const double a1 = static_cast<double>(p_goal_dir) * kTau / 16.0;
	const double tax = std::sin(a0) * length;
	const double tay = -std::cos(a0) * length;
	const double tbx = std::sin(a1) * length;
	const double tby = -std::cos(a1) * length;
	const int steps = std::max(4, static_cast<int>(std::ceil(length / 0.25)));

	std::vector<Vector2i> out;
	out.reserve(static_cast<size_t>(steps) * 3u);
	for (int s = 1; s < steps; ++s) {
		const double t = static_cast<double>(s) / static_cast<double>(steps);
		const double t2 = t * t;
		const double t3 = t2 * t;
		const double h0 = t3 - 2.0 * t2 + t;
		const double h1 = -2.0 * t3 + 3.0 * t2;
		const double h2 = t3 - t2;
		const double px = tax * h0 + bx * h1 + tbx * h2;
		const double py = tay * h0 + by * h1 + tby * h2;

		const double d0 = 3.0 * t2 - 4.0 * t + 1.0;
		const double d1 = -6.0 * t2 + 6.0 * t;
		const double d2 = 3.0 * t2 - 2.0 * t;
		const double tanx = tax * d0 + bx * d1 + tbx * d2;
		const double tany = tay * d0 + by * d1 + tby * d2;
		const double tlen = std::sqrt(tanx * tanx + tany * tany);
		const double nx = (tlen > 0.0) ? (-tany / tlen) : 0.0;
		const double ny = (tlen > 0.0) ? (tanx / tlen) : 0.0;

		constexpr double kSides[3] = {-kHalfWidth, 0.0, kHalfWidth};
		for (double side : kSides) {
			const int tx = static_cast<int>(std::floor(px + nx * side));
			const int ty = static_cast<int>(std::floor(py + ny * side));
			const Vector2i v(tx, ty);
			if (std::find(out.begin(), out.end(), v) == out.end()) {
				out.push_back(v);
			}
		}
	}
	return out;
}

struct HeapNode {
	double f;
	double g;
	int x;
	int y;
	int dir;
	uint32_t seq;
};

struct HeapCompare {
	bool operator()(const HeapNode &a, const HeapNode &b) const {
		if (a.f != b.f) {
			return a.f > b.f;
		}
		return a.seq > b.seq;
	}
};

struct CameStep {
	uint64_t prev_key;
	int px;
	int py;
	int pdir;
	int ext_idx;
	bool has_prev;
};

} // namespace

void RailPlannerNative::set_extensions(const Dictionary &p_data) {
	for (int d = 0; d < NUM_DIRS; ++d) {
		_ext[d].clear();
	}
	_ext_loaded = false;
	const Variant ext_v = p_data.get("ext", Dictionary());
	if (ext_v.get_type() != Variant::DICTIONARY) {
		return;
	}
	const Dictionary ext = ext_v;
	bool any = false;
	for (int d = 0; d < NUM_DIRS; ++d) {
		const String key = String::num_int64(d);
		if (!ext.has(key)) {
			continue;
		}
		const Variant list_v = ext[key];
		if (list_v.get_type() != Variant::ARRAY) {
			continue;
		}
		const Array list = list_v;
		const int64_t count = list.size();
		_ext[d].reserve(static_cast<size_t>(count));
		for (int64_t i = 0; i < count; ++i) {
			const Variant ev = list[i];
			if (ev.get_type() != Variant::ARRAY) {
				continue;
			}
			const Array e = ev;
			if (e.size() < 7) {
				continue;
			}
			ExtEntry entry;
			entry.name = String(e[0]);
			entry.elevated_name = String("elevated-") + entry.name;
			entry.rail_dir = static_cast<int>(e[1]);
			entry.dx = static_cast<int>(e[2]);
			entry.dy = static_cast<int>(e[3]);
			entry.goal_dir = static_cast<int>(e[4]);
			if (entry.goal_dir < 0 || entry.goal_dir >= NUM_DIRS) {
				continue;
			}
			entry.goal_dx = static_cast<int>(e[5]);
			entry.goal_dy = static_cast<int>(e[6]);
			entry.step_cost = std::hypot(static_cast<double>(entry.goal_dx), static_cast<double>(entry.goal_dy));
			if (entry.name.begins_with("curved")) {
				entry.step_cost += 0.6;
			}
			entry.tiles = compute_piece_tiles(d, entry.goal_dir, entry.goal_dx, entry.goal_dy);
			entry.raw = e;
			_ext[d].push_back(std::move(entry));
			any = true;
		}
	}
	_ext_loaded = any;
}

void RailPlannerNative::set_obstacles(const Dictionary &p_chunks, int64_t p_owner_id, int64_t p_rev) {
	_obs_chunks.clear();
	_obs_piece_cache.clear();
	_obs_owner_id = p_owner_id;
	_obs_rev = p_rev;
	_last_cx = 0x3fffffff;
	_last_cy = 0x3fffffff;
	_last_grid = nullptr;

	const Array keys = p_chunks.keys();
	const int64_t n = keys.size();
	_obs_chunks.reserve(static_cast<size_t>(n));
	for (int64_t i = 0; i < n; ++i) {
		const Variant &kv = keys[i];
		if (kv.get_type() != Variant::VECTOR2I) {
			continue;
		}
		const Vector2i c = kv;
		const Variant gv = p_chunks[kv];
		if (gv.get_type() != Variant::PACKED_BYTE_ARRAY) {
			continue;
		}
		const PackedByteArray arr = gv;
		std::vector<uint8_t> vec;
		if (arr.size() == CHUNK * CHUNK) {
			vec.resize(CHUNK * CHUNK);
			std::memcpy(vec.data(), arr.ptr(), CHUNK * CHUNK);
		}
		_obs_chunks.emplace(pack_chunk_key(c.x, c.y), std::move(vec));
	}
}

void RailPlannerNative::set_obstacle_chunk(Vector2i p_chunk, const PackedByteArray &p_grid) {
	std::vector<uint8_t> vec;
	if (p_grid.size() == CHUNK * CHUNK) {
		vec.resize(CHUNK * CHUNK);
		std::memcpy(vec.data(), p_grid.ptr(), CHUNK * CHUNK);
	}
	_obs_chunks[pack_chunk_key(p_chunk.x, p_chunk.y)] = std::move(vec);
	_obs_piece_cache.clear();
	_last_cx = 0x3fffffff;
	_last_cy = 0x3fffffff;
	_last_grid = nullptr;
}

void RailPlannerNative::erase_obstacle_chunk(Vector2i p_chunk) {
	_obs_chunks.erase(pack_chunk_key(p_chunk.x, p_chunk.y));
	_obs_piece_cache.clear();
	_last_cx = 0x3fffffff;
	_last_cy = 0x3fffffff;
	_last_grid = nullptr;
}

void RailPlannerNative::clear_obstacles() {
	_obs_chunks.clear();
	_obs_piece_cache.clear();
	_obs_owner_id = 0;
	_obs_rev = 0;
	_last_cx = 0x3fffffff;
	_last_cy = 0x3fffffff;
	_last_grid = nullptr;
}

bool RailPlannerNative::_grid_tile_blocked(int p_tx, int p_ty, Object *p_grid_source) {
	const int32_t cx = floor_div32(p_tx);
	const int32_t cy = floor_div32(p_ty);
	if (cx != _last_cx || cy != _last_cy) {
		_last_cx = cx;
		_last_cy = cy;
		const int64_t ck = pack_chunk_key(cx, cy);
		auto it = _obs_chunks.find(ck);
		if (it == _obs_chunks.end()) {
			if (p_grid_source != nullptr) {
				const Variant gv = p_grid_source->call("_merged_grid", Vector2i(cx, cy));
				std::vector<uint8_t> vec;
				if (gv.get_type() == Variant::PACKED_BYTE_ARRAY) {
					const PackedByteArray arr = gv;
					if (arr.size() == CHUNK * CHUNK) {
						vec.resize(CHUNK * CHUNK);
						std::memcpy(vec.data(), arr.ptr(), CHUNK * CHUNK);
					}
				}
				it = _obs_chunks.emplace(ck, std::move(vec)).first;
				_last_grid = &it->second;
			} else {
				_last_grid = nullptr;
			}
		} else {
			_last_grid = &it->second;
		}
	}
	if (_last_grid == nullptr || _last_grid->empty()) {
		return false;
	}
	const int lx = p_tx - cx * CHUNK;
	const int ly = p_ty - cy * CHUNK;
	return (*_last_grid)[static_cast<size_t>((ly << 5) | lx)] != 0;
}

bool RailPlannerNative::_grid_piece_blocked(int p_fx, int p_fy, int p_dir, int p_index, Object *p_grid_source) {
	const uint64_t pk = pack_piece_key(p_fx, p_fy, p_dir, p_index);
	if (p_index < 16) {
		const auto it = _obs_piece_cache.find(pk);
		if (it != _obs_piece_cache.end()) {
			return it->second != 0;
		}
	}
	bool blocked = false;
	const std::vector<Vector2i> &tiles = _ext[p_dir][static_cast<size_t>(p_index)].tiles;
	for (const Vector2i &off : tiles) {
		if (_grid_tile_blocked(p_fx + off.x, p_fy + off.y, p_grid_source)) {
			blocked = true;
			break;
		}
	}
	if (p_index < 16 && _obs_piece_cache.size() < kMaxCachedPieces) {
		_obs_piece_cache.emplace(pk, blocked ? 1 : 0);
	}
	return blocked;
}

bool RailPlannerNative::is_tile_blocked(Vector2i p_tile) const {
	const int32_t cx = floor_div32(p_tile.x);
	const int32_t cy = floor_div32(p_tile.y);
	const auto it = _obs_chunks.find(pack_chunk_key(cx, cy));
	if (it == _obs_chunks.end() || it->second.empty()) {
		return false;
	}
	const int lx = p_tile.x - cx * CHUNK;
	const int ly = p_tile.y - cy * CHUNK;
	return it->second[static_cast<size_t>((ly << 5) | lx)] != 0;
}

PackedVector2Array RailPlannerNative::piece_tiles(int p_dir, int p_index) const {
	PackedVector2Array out;
	if (p_dir < 0 || p_dir >= NUM_DIRS) {
		return out;
	}
	const auto &list = _ext[p_dir];
	if (p_index < 0 || p_index >= static_cast<int>(list.size())) {
		return out;
	}
	const auto &tiles = list[static_cast<size_t>(p_index)].tiles;
	out.resize(static_cast<int64_t>(tiles.size()));
	for (size_t i = 0; i < tiles.size(); ++i) {
		out[static_cast<int64_t>(i)] = Vector2(static_cast<float>(tiles[i].x), static_cast<float>(tiles[i].y));
	}
	return out;
}

Array RailPlannerNative::find_path(Vector2i p_start, int p_dir, int p_layer, Vector2 p_goal,
		int p_max_expansions, float p_avoid_weight,
		const Variant &p_avoid, bool p_use_obstacles) {
	if (!_ext_loaded || p_dir < 0 || p_dir >= NUM_DIRS) {
		return Array();
	}
	const double gx = static_cast<double>(p_goal.x);
	const double gy = static_cast<double>(p_goal.y);
	const double start_dist = dist2d(p_start.x, p_start.y, gx, gy);
	if (start_dist > static_cast<double>(MAX_REACH)) {
		return Array();
	}

	const bool elevated = (p_layer == 1);
	const bool avoid_active = p_use_obstacles && !elevated;
	const double weight = avoid_active ? static_cast<double>(p_avoid_weight) : 1.0;
	const int budget = p_max_expansions;

	Object *grid_source = nullptr;
	Object *mock_avoid = nullptr;
	if (avoid_active) {
		if (p_avoid.get_type() == Variant::OBJECT) {
			Object *obj = p_avoid;
			if (obj != nullptr) {
				if (obj->has_method("_merged_grid")) {
					grid_source = obj;
					const int64_t oid = static_cast<int64_t>(obj->get_instance_id());
					const int64_t orev = static_cast<int64_t>(obj->get("_nat_rev"));
					if (oid != _obs_owner_id || orev != _obs_rev) {
						const Variant mv = obj->get("_merged");
						if (mv.get_type() == Variant::DICTIONARY) {
							set_obstacles(mv, oid, orev);
						} else {
							clear_obstacles();
							_obs_owner_id = oid;
							_obs_rev = orev;
						}
					}
				} else {
					mock_avoid = obj;
				}
			}
		}
		const int goal_tx = static_cast<int>(std::floor(gx));
		const int goal_ty = static_cast<int>(std::floor(gy));
		if (mock_avoid != nullptr) {
			if (static_cast<bool>(mock_avoid->call("blocked", Vector2i(goal_tx, goal_ty)))) {
				return Array();
			}
		} else if (_grid_tile_blocked(goal_tx, goal_ty, grid_source)) {
			return Array();
		}
	}

	std::priority_queue<HeapNode, std::vector<HeapNode>, HeapCompare> heap;
	std::unordered_map<uint64_t, double> best_g;
	std::unordered_map<uint64_t, CameStep> came;
	best_g.reserve(static_cast<size_t>(std::min(budget, 4096)) * 2u);
	came.reserve(static_cast<size_t>(std::min(budget, 4096)) * 2u);

	const uint64_t start_key = pack_state_key(p_start.x, p_start.y, p_dir);
	best_g.emplace(start_key, 0.0);
	uint32_t seq = 0;
	heap.push({start_dist * weight, 0.0, p_start.x, p_start.y, p_dir, seq++});

	int expansions = 0;
	while (!heap.empty() && expansions < budget) {
		const HeapNode cur = heap.top();
		heap.pop();

		const uint64_t k = pack_state_key(cur.x, cur.y, cur.dir);
		const auto bg_it = best_g.find(k);
		if (bg_it != best_g.end() && cur.g > bg_it->second + 0.001) {
			continue;
		}
		if ((cur.x != p_start.x || cur.y != p_start.y) && dist2d(cur.x, cur.y, gx, gy) <= 1.2) {
			std::vector<CameStep> rev;
			uint64_t ck = k;
			while (true) {
				const auto cit = came.find(ck);
				if (cit == came.end() || !cit->second.has_prev) {
					break;
				}
				rev.push_back(cit->second);
				if (static_cast<int>(rev.size()) > MAX_PIECES) {
					return Array();
				}
				ck = cit->second.prev_key;
			}
			Array out;
			out.resize(static_cast<int64_t>(rev.size()));
			for (size_t ri = 0; ri < rev.size(); ++ri) {
				const CameStep &st = rev[rev.size() - 1u - ri];
				const ExtEntry &ext = _ext[st.pdir][static_cast<size_t>(st.ext_idx)];
				Dictionary piece;
				piece["name"] = elevated ? ext.elevated_name : ext.name;
				piece["pos"] = Vector2i(st.px + ext.dx, st.py + ext.dy);
				piece["dir"] = ext.rail_dir;
				Array end_arr;
				end_arr.resize(2);
				end_arr[0] = Vector2i(st.px + ext.goal_dx, st.py + ext.goal_dy);
				end_arr[1] = ext.goal_dir;
				piece["end"] = end_arr;
				Array ext_arr;
				ext_arr.resize(3);
				ext_arr[0] = Vector2i(st.px, st.py);
				ext_arr[1] = st.pdir;
				ext_arr[2] = st.ext_idx;
				piece["ext"] = ext_arr;
				out[static_cast<int64_t>(ri)] = piece;
			}
			return out;
		}

		expansions += 1;
		const std::vector<ExtEntry> &options = _ext[cur.dir];
		const int opt_count = static_cast<int>(options.size());
		for (int i = 0; i < opt_count; ++i) {
			const ExtEntry &e = options[static_cast<size_t>(i)];
			if (avoid_active) {
				if (mock_avoid != nullptr) {
					if (static_cast<bool>(mock_avoid->call("piece_blocked", Vector2i(cur.x, cur.y), cur.dir, i, e.raw))) {
						continue;
					}
				} else if (_grid_piece_blocked(cur.x, cur.y, cur.dir, i, grid_source)) {
					continue;
				}
			}
			const int nx = cur.x + e.goal_dx;
			const int ny = cur.y + e.goal_dy;
			const int nd = e.goal_dir;
			const double ng = cur.g + e.step_cost;
			const uint64_t nk = pack_state_key(nx, ny, nd);
			const auto n_it = best_g.find(nk);
			const double old_g = (n_it != best_g.end()) ? n_it->second : std::numeric_limits<double>::infinity();
			if (ng < old_g) {
				best_g[nk] = ng;
				came[nk] = {k, cur.x, cur.y, cur.dir, i, true};
				const double f = ng + dist2d(nx, ny, gx, gy) * weight;
				heap.push({f, ng, nx, ny, nd, seq++});
			}
		}
	}
	return Array();
}

Array RailPlannerNative::find_path_to_layer(Vector2i p_start, int p_dir, int p_layer, Vector2i p_goal,
		const PackedInt32Array &p_goal_dirs, int p_max_expansions, float p_weight) const {
	if (!_ext_loaded || p_dir < 0 || p_dir >= NUM_DIRS) {
		return Array();
	}
	const double gx = static_cast<double>(p_goal.x);
	const double gy = static_cast<double>(p_goal.y);
	const double weight = static_cast<double>(p_weight);
	const double start_dist = dist2d(p_start.x, p_start.y, gx, gy);
	if (start_dist > static_cast<double>(MAX_REACH)) {
		return Array();
	}
	// No wide loops to a rail that is too near for a ramp.
	const double longest = 2.0 * start_dist + 48.0;
	uint32_t goal_dirs = 0;
	for (int64_t i = 0; i < p_goal_dirs.size(); ++i) {
		goal_dirs |= 1u << (static_cast<uint32_t>(p_goal_dirs[i]) & 0xFu);
	}
	// The least track a way still needs for its turns, by the direction it has now: a ramp lies north, east, south
	// or west. Without this a way that must turn round looks short, and the search tries everything near it.
	double turn_cost = std::numeric_limits<double>::infinity();
	for (int d = 0; d < NUM_DIRS; ++d) {
		for (const ExtEntry &e : _ext[d]) {
			const int turned = turn_between(d, e.goal_dir);
			if (turned > 0) {
				turn_cost = std::min(turn_cost, e.step_cost / turned);
			}
		}
	}
	if (goal_dirs == 0 || !std::isfinite(turn_cost)) {
		return Array();
	}
	std::array<double, NUM_DIRS> turns_after; // the ramp
	std::array<double, NUM_DIRS> turns_before;
	for (int d = 0; d < NUM_DIRS; ++d) {
		int least = NUM_DIRS;
		for (int g = 0; g < NUM_DIRS; ++g) {
			if (((goal_dirs >> g) & 1u) != 0u) {
				least = std::min(least, turn_between(d, g));
			}
		}
		turns_after[d] = turn_cost * least;
	}
	for (int d = 0; d < NUM_DIRS; ++d) {
		double least = std::numeric_limits<double>::infinity();
		for (int c = 0; c < NUM_DIRS; c += 4) {
			least = std::min(least, turn_cost * turn_between(d, c) + turns_after[c]);
		}
		turns_before[d] = kRampLength + least;
	}
	// The least way left over the ground from a place, a ramp in one of the four directions in it if still to come.
	const auto way_left = [&](int p_x, int p_y, bool p_ramped) {
		if (p_ramped) {
			return dist2d(p_x, p_y, gx, gy);
		}
		const double dx = std::abs(gx - p_x);
		const double dy = std::abs(gy - p_y);
		return kRampLength + std::hypot(std::max(dx, dy) - kRampLength, std::min(dx, dy));
	};

	struct Node {
		double f;
		double g;
		int x;
		int y;
		int dir;
		bool ramped;
		uint32_t seq;
	};
	struct Later {
		bool operator()(const Node &a, const Node &b) const {
			return a.f != b.f ? a.f > b.f : a.seq > b.seq;
		}
	};
	// How a state was reached: from px, py, pdir by an extension, or by the ramp (ext_idx -1).
	struct Step {
		uint64_t prev_key;
		int px;
		int py;
		int pdir;
		int ext_idx;
		bool elevated;
	};

	std::priority_queue<Node, std::vector<Node>, Later> heap;
	std::unordered_map<uint64_t, double> best_g;
	std::unordered_map<uint64_t, Step> came;
	const size_t room = static_cast<size_t>(std::clamp(p_max_expansions, 0, 4096)) * 2u;
	best_g.reserve(room);
	came.reserve(room);
	const uint64_t start_key = pack_layer_key(p_start.x, p_start.y, p_dir, false);
	best_g.emplace(start_key, 0.0);
	uint32_t seq = 0;
	heap.push({0.0, 0.0, p_start.x, p_start.y, p_dir, false, seq++});

	int expansions = 0;
	while (!heap.empty() && expansions < p_max_expansions) {
		const Node cur = heap.top();
		heap.pop();
		const uint64_t k = pack_layer_key(cur.x, cur.y, cur.dir, cur.ramped);
		const auto bg_it = best_g.find(k);
		if (bg_it != best_g.end() && cur.g > bg_it->second + 0.001) {
			continue;
		}
		if (cur.ramped && cur.x == p_goal.x && cur.y == p_goal.y && ((goal_dirs >> cur.dir) & 1u) != 0u) {
			std::vector<std::pair<uint64_t, Step>> rev;
			for (uint64_t ck = k; ck != start_key;) {
				const auto cit = came.find(ck);
				if (cit == came.end() || static_cast<int>(rev.size()) >= MAX_PIECES) {
					return Array();
				}
				rev.push_back(*cit);
				ck = cit->second.prev_key;
			}
			Array out;
			for (size_t ri = rev.size(); ri-- > 0;) {
				const Step &st = rev[ri].second;
				Dictionary piece;
				Array end_arr;
				if (st.ext_idx < 0) {
					const double a = static_cast<double>(st.pdir) * kTau / 16.0;
					const Vector2i ahead(static_cast<int>(std::lround(std::sin(a))), -static_cast<int>(std::lround(std::cos(a))));
					const Vector2i from(st.px, st.py);
					piece["name"] = "rail-ramp";
					piece["pos"] = from + ahead * (kRampLength / 2);
					// A ramp faces up; from elevated rails it is run the other way.
					piece["dir"] = p_layer == 0 ? st.pdir : (st.pdir + 8) % 16;
					end_arr.push_back(from + ahead * kRampLength);
					end_arr.push_back(st.pdir);
				} else {
					const ExtEntry &ext = _ext[st.pdir][static_cast<size_t>(st.ext_idx)];
					piece["name"] = st.elevated ? ext.elevated_name : ext.name;
					piece["pos"] = Vector2i(st.px + ext.dx, st.py + ext.dy);
					piece["dir"] = ext.rail_dir;
					end_arr.push_back(Vector2i(st.px + ext.goal_dx, st.py + ext.goal_dy));
					end_arr.push_back(ext.goal_dir);
					Array ext_arr;
					ext_arr.push_back(Vector2i(st.px, st.py));
					ext_arr.push_back(st.pdir);
					ext_arr.push_back(st.ext_idx);
					piece["ext"] = ext_arr;
				}
				piece["end"] = end_arr;
				out.push_back(piece);
			}
			return out;
		}

		expansions += 1;
		const bool elevated = (p_layer == 1) != cur.ramped;
		const auto reach = [&](int p_x, int p_y, int p_to_dir, bool p_ramped, double p_cost, int p_ext) {
			const double ng = cur.g + p_cost;
			const double left = way_left(p_x, p_y, p_ramped);
			const double turns = (p_ramped ? turns_after : turns_before)[p_to_dir];
			if (ng + std::max(left, turns) > longest) {
				return;
			}
			const uint64_t nk = pack_layer_key(p_x, p_y, p_to_dir, p_ramped);
			const auto n_it = best_g.find(nk);
			if (n_it != best_g.end() && ng >= n_it->second) {
				return;
			}
			best_g[nk] = ng;
			came[nk] = {k, cur.x, cur.y, cur.dir, p_ext, elevated};
			heap.push({ng + std::max(left * weight, turns), ng, p_x, p_y, p_to_dir, p_ramped, seq++});
		};
		if (!cur.ramped && cur.dir % 4 == 0) {
			const int ax = cur.dir == 4 ? 1 : (cur.dir == 12 ? -1 : 0);
			const int ay = cur.dir == 0 ? -1 : (cur.dir == 8 ? 1 : 0);
			reach(cur.x + ax * kRampLength, cur.y + ay * kRampLength, cur.dir, true, kRampLength, -1);
		}
		const std::vector<ExtEntry> &options = _ext[cur.dir];
		for (size_t i = 0; i < options.size(); ++i) {
			const ExtEntry &e = options[i];
			reach(cur.x + e.goal_dx, cur.y + e.goal_dy, e.goal_dir, cur.ramped,
					cur.ramped ? e.step_cost : e.step_cost * kBeforeRampCost, static_cast<int>(i));
		}
	}
	return Array();
}

void RailPlannerNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_extensions", "data"), &RailPlannerNative::set_extensions);
	ClassDB::bind_method(D_METHOD("has_extensions"), &RailPlannerNative::has_extensions);
	ClassDB::bind_method(D_METHOD("set_obstacles", "chunks", "owner_id", "rev"), &RailPlannerNative::set_obstacles,
			DEFVAL(0), DEFVAL(0));
	ClassDB::bind_method(D_METHOD("set_obstacle_chunk", "chunk", "grid"), &RailPlannerNative::set_obstacle_chunk);
	ClassDB::bind_method(D_METHOD("erase_obstacle_chunk", "chunk"), &RailPlannerNative::erase_obstacle_chunk);
	ClassDB::bind_method(D_METHOD("clear_obstacles"), &RailPlannerNative::clear_obstacles);
	ClassDB::bind_method(D_METHOD("obstacles_owner"), &RailPlannerNative::obstacles_owner);
	ClassDB::bind_method(D_METHOD("obstacles_rev"), &RailPlannerNative::obstacles_rev);
	ClassDB::bind_method(D_METHOD("is_tile_blocked", "tile"), &RailPlannerNative::is_tile_blocked);
	ClassDB::bind_method(D_METHOD("piece_tiles", "dir", "index"), &RailPlannerNative::piece_tiles);
	ClassDB::bind_method(D_METHOD("find_path", "start", "dir", "layer", "goal", "max_expansions",
			"avoid_weight", "avoid", "use_obstacles"), &RailPlannerNative::find_path,
			DEFVAL(Variant()), DEFVAL(false));
	ClassDB::bind_method(D_METHOD("find_path_to_layer", "start", "dir", "layer", "goal", "goal_dirs",
			"max_expansions", "weight"), &RailPlannerNative::find_path_to_layer);
}

} // namespace godot
