// SPDX-License-Identifier: GPL-3.0-or-later
#include "world_store_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/rect2.hpp>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <limits>

namespace godot {

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kTau = kPi * 2.0;

inline uint64_t pack_i32(int32_t x, int32_t y) {
	return (static_cast<uint64_t>(static_cast<uint32_t>(x)) << 32) |
			static_cast<uint64_t>(static_cast<uint32_t>(y));
}

inline int32_t floor_div_chunk(double pos) {
	return static_cast<int32_t>(std::floor(pos / 32.0));
}

inline int32_t floor_tile(double pos) {
	return static_cast<int32_t>(std::floor(pos));
}

inline int32_t floor_cell(double pos, double cell_size) {
	return static_cast<int32_t>(std::floor(pos / cell_size));
}

inline int32_t posmod_i(int32_t a, int32_t m) {
	int32_t r = a % m;
	return r < 0 ? r + m : r;
}

inline void erase_slot_from_vec(std::vector<uint32_t> &vec, uint32_t slot) {
	for (size_t i = vec.size(); i > 0; --i) {
		if (vec[i - 1] == slot) {
			vec[i - 1] = vec.back();
			vec.pop_back();
		}
	}
}

bool is_hidden_proto_name(const String &name) {
	if (name.begins_with("dummy-")) {
		return true;
	}
	return name == "proxy-container" || name == "hidden-electric-energy-interface" ||
			name == "factorio-logo-11tiles" || name == "factorio-logo-16tiles" ||
			name == "factorio-logo-22tiles" || name == "wube-logo-space-platform";
}

uint32_t compute_flags_for_type(const String &type) {
	if (type == "corpse" || type == "character-corpse" || type == "rail-remnants") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_REMNANT;
	}
	if (type == "pipe") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_PIPE_FLUID | WorldStoreNative::PF_PIPE_PLAIN;
	}
	if (type == "infinity-pipe") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_PIPE_FLUID;
	}
	if (type == "pipe-to-ground") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_PIPE_GROUND;
	}
	if (type == "heat-pipe") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_PIPE_HEAT;
	}
	if (type == "transport-belt") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_BELT | WorldStoreNative::PF_BELT_CAPPED;
	}
	if (type == "underground-belt" || type == "linked-belt") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_BELT | WorldStoreNative::PF_BELT_CAPPED |
				WorldStoreNative::PF_BELT_UNDER;
	}
	if (type == "splitter" || type == "lane-splitter") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_BELT | WorldStoreNative::PF_BELT_CAPPED;
	}
	if (type == "loader" || type == "loader-1x1") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_BELT;
	}
	if (type == "wall") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_WALL;
	}
	if (type == "gate") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_GATE;
	}
	if (type == "cargo-bay") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_CARGO | WorldStoreNative::PF_CARGO_BAY;
	}
	if (type == "space-platform-hub" || type == "cargo-landing-pad") {
		return WorldStoreNative::PF_COMPUTED | WorldStoreNative::PF_CARGO;
	}
	return WorldStoreNative::PF_COMPUTED;
}

float default_height_for(const String &type, float bx0, float by0, float bx1, float by1) {
	struct TypeH {
		const char *name;
		float h;
	};
	static const TypeH kHeights[] = {
		{ "transport-belt", 0.15f }, { "underground-belt", 0.45f }, { "splitter", 0.35f },
		{ "lane-splitter", 0.35f }, { "loader", 0.4f }, { "loader-1x1", 0.4f }, { "linked-belt", 0.4f },
		{ "inserter", 0.3f }, { "pipe", 0.4f }, { "pipe-to-ground", 0.45f }, { "pump", 0.6f },
		{ "heat-pipe", 0.25f }, { "valve", 0.5f },
		{ "straight-rail", 0.12f }, { "half-diagonal-rail", 0.12f }, { "curved-rail-a", 0.12f },
		{ "curved-rail-b", 0.12f }, { "legacy-straight-rail", 0.12f }, { "legacy-curved-rail", 0.12f },
		{ "rail-signal", 1.6f }, { "rail-chain-signal", 1.6f },
		{ "train-stop", 2.2f }, { "electric-pole", 3.0f }, { "lamp", 0.7f }, { "power-switch", 0.8f },
		{ "container", 0.8f }, { "logistic-container", 0.8f }, { "linked-container", 0.8f },
		{ "infinity-container", 0.8f },
		{ "assembling-machine", 2.2f }, { "furnace", 1.6f }, { "mining-drill", 1.4f }, { "lab", 1.6f },
		{ "boiler", 1.6f }, { "generator", 2.0f }, { "burner-generator", 1.6f }, { "offshore-pump", 0.8f },
		{ "storage-tank", 2.4f }, { "radar", 2.6f }, { "roboport", 2.6f }, { "beacon", 2.0f },
		{ "solar-panel", 0.5f }, { "accumulator", 1.6f }, { "reactor", 2.2f }, { "rocket-silo", 4.0f },
		{ "ammo-turret", 1.4f }, { "electric-turret", 1.6f }, { "fluid-turret", 1.4f },
		{ "artillery-turret", 2.0f }, { "turret", 1.2f }, { "wall", 1.4f }, { "gate", 1.2f },
		{ "land-mine", 0.1f },
		{ "arithmetic-combinator", 0.6f }, { "decider-combinator", 0.6f }, { "constant-combinator", 0.6f },
		{ "selector-combinator", 0.6f }, { "programmable-speaker", 1.4f }, { "display-panel", 0.6f },
		{ "tree", 3.0f }, { "plant", 2.0f }, { "simple-entity", 1.2f },
		{ "simple-entity-with-owner", 1.0f }, { "simple-entity-with-force", 1.0f },
		{ "cliff", 2.5f }, { "fish", 0.1f }, { "resource", 0.15f },
		{ "unit-spawner", 2.0f }, { "market", 1.6f }, { "agricultural-tower", 2.5f },
		{ "unit", 0.9f }, { "character", 1.7f }, { "car", 1.4f }, { "spider-vehicle", 2.0f },
		{ "locomotive", 2.2f }, { "cargo-wagon", 2.0f }, { "fluid-wagon", 2.0f }, { "artillery-wagon", 2.2f },
		{ "logistic-robot", 0.4f }, { "construction-robot", 0.4f }, { "combat-robot", 0.4f },
		{ "capture-robot", 0.4f },
		{ "asteroid", 1.0f }, { "spider-unit", 1.5f }, { "segmented-unit", 1.5f }, { "segment", 1.5f },
	};
	for (const TypeH &entry : kHeights) {
		if (type == entry.name) {
			return entry.h;
		}
	}
	float sx = bx1 - bx0;
	float sy = by1 - by0;
	return std::clamp(std::min(sx, sy) * 0.6f, 0.3f, 3.0f);
}

inline void box_rect_into(float bx0, float by0, float bx1, float by1,
		float px, float py, int32_t dir,
		float &out_x0, float &out_y0, float &out_x1, float &out_y1) {
	int32_t q = posmod_i(static_cast<int32_t>(std::lround(static_cast<double>(dir) / 4.0)), 4);
	float ax = bx0;
	float ay = by0;
	float bx = bx1;
	float by = by1;
	switch (q) {
		case 1:
			ax = -by1;
			ay = bx0;
			bx = -by0;
			by = bx1;
			break;
		case 2:
			ax = -bx1;
			ay = -by1;
			bx = -bx0;
			by = -by0;
			break;
		case 3:
			ax = by0;
			ay = -bx1;
			bx = by1;
			by = -bx0;
			break;
		default:
			break;
	}
	out_x0 = px + ax;
	out_y0 = py + ay;
	out_x1 = px + bx;
	out_y1 = py + by;
}

inline bool rect_has_point(float x0, float y0, float x1, float y1, double px, double py) {
	return px >= static_cast<double>(x0) && py >= static_cast<double>(y0) &&
			px < static_cast<double>(x1) && py < static_cast<double>(y1);
}

inline bool ray_box(const Vector3 &from, const Vector3 &dir,
		double lx, double ly, double lz,
		double hx, double hy, double hz,
		double &out_t, Vector3 &out_normal) {
	double t0 = -std::numeric_limits<double>::infinity();
	double t1 = std::numeric_limits<double>::infinity();
	Vector3 normal(0.0, 0.0, 0.0);
	const double lo[3] = { lx, ly, lz };
	const double hi[3] = { hx, hy, hz };
	const double fo[3] = { from.x, from.y, from.z };
	const double fd[3] = { dir.x, dir.y, dir.z };

	for (int axis = 0; axis < 3; ++axis) {
		double o = fo[axis];
		double d = fd[axis];
		if (std::abs(d) < 1e-9) {
			if (o < lo[axis] || o > hi[axis]) {
				return false;
			}
			continue;
		}
		double a = (lo[axis] - o) / d;
		double b = (hi[axis] - o) / d;
		double n = -1.0;
		if (a > b) {
			double tmp = a;
			a = b;
			b = tmp;
			n = 1.0;
		}
		if (a > t0) {
			t0 = a;
			normal = Vector3(0.0, 0.0, 0.0);
			normal[axis] = n;
		}
		if (b < t1) {
			t1 = b;
		}
		if (t0 > t1) {
			return false;
		}
	}
	if (t0 < 0.0) {
		return false;
	}
	out_t = t0;
	out_normal = normal;
	return true;
}

inline Vector2i sector_vec(int32_t sector) {
	if (sector < 0) {
		return Vector2i(0, 0);
	}
	double a = static_cast<double>(sector) * kTau / static_cast<double>(WorldStoreNative::SECTORS);
	return Vector2i(static_cast<int32_t>(std::lround(std::cos(a) * 256.0)),
			static_cast<int32_t>(std::lround(std::sin(a) * 256.0)));
}

inline int64_t distance_along_i(int64_t dx, int64_t dy, int32_t fx, int32_t fy) {
	int64_t m = (dx * dx + dy * dy) * 65536LL;
	int64_t dot = dx * fx + dy * fy;
	if (dot < 0) {
		m += static_cast<int64_t>(WorldStoreNative::BEHIND) * dot * dot;
	}
	return m >> 16;
}

inline int64_t chunk_rank_with_lead_i(int64_t dx, int64_t dy, int32_t fx, int32_t fy, int32_t lx, int32_t ly, bool walk_mode = true) {
	if (lx == 0 && ly == 0) {
		return distance_along_i(dx, dy, fx, fy);
	}
	if (!walk_mode) {
		// Exact base (3359b6087) formula for --stream-lookahead-walk=off rollback.
		int64_t d2 = dx * dx + dy * dy;
		return (d2 <= 4) ? d2 : (4 + distance_along_i(dx - static_cast<int64_t>(lx), dy - static_cast<int64_t>(ly), fx, fy));
	}
	int64_t cheb = std::max(std::llabs(dx), std::llabs(dy));
	if (cheb <= 2) {
		return distance_along_i(dx, dy, fx, fy);
	}
	int64_t f_max = 2LL * (std::min<int64_t>(std::llabs(static_cast<int64_t>(fx)), 100000LL) +
			std::min<int64_t>(std::llabs(static_cast<int64_t>(fy)), 100000LL));
	int64_t collar_base = 9LL + ((static_cast<int64_t>(WorldStoreNative::BEHIND) * f_max * f_max) >> 16);
	return collar_base + distance_along_i(dx - static_cast<int64_t>(lx), dy - static_cast<int64_t>(ly), fx, fy);
}

constexpr int32_t kPipeStepX[4] = { 0, 1, 0, -1 };
constexpr int32_t kPipeStepY[4] = { -1, 0, 1, 0 };
constexpr int32_t kCargoAroundX[8] = { -1, 0, 1, 1, 1, 0, -1, -1 };
constexpr int32_t kCargoAroundY[8] = { -1, -1, -1, 0, 1, 1, 1, 0 };

} // namespace

// --- Prototypes ---------------------------------------------------------------------------------

const WorldStoreNative::ProtoEntry *WorldStoreNative::find_proto(int32_t id) const {
	if (id >= 0 && static_cast<size_t>(id) < protos_.size()) {
		const ProtoEntry &pe = protos_[static_cast<size_t>(id)];
		return pe.valid ? &pe : nullptr;
	}
	auto it = protos_overflow_.find(id);
	if (it != protos_overflow_.end() && it->second.valid) {
		return &it->second;
	}
	return nullptr;
}

WorldStoreNative::ProtoEntry *WorldStoreNative::find_proto_mut(int32_t id) {
	if (id >= 0 && static_cast<size_t>(id) < protos_.size()) {
		ProtoEntry &pe = protos_[static_cast<size_t>(id)];
		return pe.valid ? &pe : nullptr;
	}
	auto it = protos_overflow_.find(id);
	if (it != protos_overflow_.end() && it->second.valid) {
		return &it->second;
	}
	return nullptr;
}

void WorldStoreNative::update_proto_reach(const ProtoEntry &pe) {
	float r = std::max(
			std::max(std::abs(pe.box_min_x), std::abs(pe.box_min_y)),
			std::max(std::abs(pe.box_max_x), std::abs(pe.box_max_y)));
	if (r > max_proto_reach_) {
		max_proto_reach_ = r;
	}
}

void WorldStoreNative::recompute_all_proto_reach() {
	max_proto_reach_ = 0.0f;
	for (const ProtoEntry &pe : protos_) {
		if (pe.valid) {
			update_proto_reach(pe);
		}
	}
	for (const auto &kv : protos_overflow_) {
		if (kv.second.valid) {
			update_proto_reach(kv.second);
		}
	}
}

void WorldStoreNative::clear_protos() {
	protos_.clear();
	protos_overflow_.clear();
	proto_count_ = 0;
	max_proto_reach_ = 0.0f;
}

void WorldStoreNative::set_entity_proto(int32_t id, const String &name, const String &type,
		int64_t flags, const Vector2 &box_min, const Vector2 &box_max, const Vector2i &tile_size,
		bool hidden, bool remnant, double height) {
	ProtoEntry pe;
	pe.valid = true;
	pe.id = id;
	uint32_t uflags = static_cast<uint32_t>(flags);
	if ((uflags & PF_COMPUTED) == 0) {
		uflags = compute_flags_for_type(type);
	}
	pe.flags = uflags;
	pe.box_min_x = static_cast<float>(box_min.x);
	pe.box_min_y = static_cast<float>(box_min.y);
	pe.box_max_x = static_cast<float>(box_max.x);
	pe.box_max_y = static_cast<float>(box_max.y);
	pe.tile_w = tile_size.x;
	pe.tile_h = tile_size.y;

	uint32_t kind = 0;
	if (hidden || is_hidden_proto_name(name)) {
		kind |= PK_HIDDEN;
	}
	if (remnant || (uflags & PF_REMNANT) != 0 || type == "corpse" || type == "rail-remnants") {
		kind |= PK_REMNANT;
	}
	if (type == "entity-ghost") {
		kind |= PK_ENTITY_GHOST;
	} else if (type == "resource") {
		kind |= PK_RESOURCE;
	} else if (type == "tile-ghost") {
		kind |= PK_TILE_GHOST;
	}
	if (type == "transport-belt") {
		kind |= PK_TRANSPORT_BELT;
	}
	if (type == "transport-belt" || type == "underground-belt" || type == "splitter" ||
			type == "lane-splitter" || type == "loader" || type == "loader-1x1" || type == "linked-belt") {
		kind |= PK_GROUND_PICK | PK_WALK_ON | PK_WALK_BELT;
	}
	if (type == "pipe-to-ground" || type == "heat-pipe") {
		kind |= PK_WALK_ON;
	}
	if (type == "rail-ramp") {
		kind |= PK_RAIL_RAMP;
		pe.rail_reach = static_cast<float>(RAMP_LENGTH * 0.5);
	} else {
		String base = type;
		bool elevated = false;
		if (type.begins_with("elevated-")) {
			elevated = true;
			base = type.substr(9);
		}
		float rreach = 0.0f;
		bool is_rail = false;
		if (base == "straight-rail" || base == "legacy-straight-rail") {
			is_rail = true;
			rreach = 1.7f;
		} else if (base == "half-diagonal-rail") {
			is_rail = true;
			rreach = 2.5f;
		} else if (base == "curved-rail-a") {
			is_rail = true;
			rreach = 2.8f;
		} else if (base == "curved-rail-b") {
			is_rail = true;
			rreach = 2.75f;
		} else if (base == "legacy-curved-rail") {
			is_rail = true;
			rreach = 4.5f;
		}
		if (is_rail) {
			kind |= PK_RAIL | PK_GROUND_PICK;
			if (elevated) {
				kind |= PK_ELEVATED_RAIL;
			} else {
				// Ground rails are in StandHeight.WALK_ON
				kind |= PK_WALK_ON;
			}
			pe.rail_reach = rreach;
		}
	}
	pe.kind = kind;
	pe.fallback_height = height >= 0.0
			? static_cast<float>(height)
			: default_height_for(type, pe.box_min_x, pe.box_min_y, pe.box_max_x, pe.box_max_y);

	bool was_valid = false;
	if (id >= 0 && id < 65536) {
		if (static_cast<size_t>(id) >= protos_.size()) {
			protos_.resize(static_cast<size_t>(id) + 1);
		}
		was_valid = protos_[static_cast<size_t>(id)].valid;
		if (was_valid && protos_[static_cast<size_t>(id)].model_height >= 0.0f) {
			pe.model_height = protos_[static_cast<size_t>(id)].model_height;
		}
		protos_[static_cast<size_t>(id)] = pe;
	} else {
		auto it = protos_overflow_.find(id);
		if (it != protos_overflow_.end()) {
			was_valid = it->second.valid;
			if (was_valid && it->second.model_height >= 0.0f) {
				pe.model_height = it->second.model_height;
			}
		}
		protos_overflow_[id] = pe;
	}
	if (!was_valid) {
		proto_count_++;
	}
	update_proto_reach(pe);
}

void WorldStoreNative::set_entity_protos(const Array &list) {
	for (int i = 0; i < list.size(); ++i) {
		Variant item = list[i];
		if (item.get_type() != Variant::ARRAY) {
			continue;
		}
		Array rec = item;
		if (rec.size() < 12) {
			continue;
		}
		int32_t id = static_cast<int32_t>(int64_t(rec[0]));
		String name = String(rec[1]);
		String type = String(rec[2]);
		Vector2 bmin(static_cast<real_t>(double(rec[3])), static_cast<real_t>(double(rec[4])));
		Vector2 bmax(static_cast<real_t>(double(rec[5])), static_cast<real_t>(double(rec[6])));
		Vector2i tsize(static_cast<int32_t>(int64_t(rec[10])), static_cast<int32_t>(int64_t(rec[11])));
		int64_t flags = static_cast<int64_t>(compute_flags_for_type(type));
		set_entity_proto(id, name, type, flags, bmin, bmax, tsize, false, false, -1.0);
	}
}

void WorldStoreNative::set_proto_height(int32_t id, double height) {
	ProtoEntry *pe = find_proto_mut(id);
	if (pe != nullptr) {
		pe->model_height = static_cast<float>(std::max(height, AIM_FLAT));
	}
}

int32_t WorldStoreNative::proto_count() const {
	return proto_count_;
}

double WorldStoreNative::get_pick_reach() const {
	return static_cast<double>(max_proto_reach_) + PICK_CELL;
}

// --- Entity Store -------------------------------------------------------------------------------

void WorldStoreNative::clear_entities() {
	slots_.clear();
	free_slots_.clear();
	id_to_slot_.clear();
	chunk_buckets_.clear();
	pick_grid_.clear();
	rail_grid_.clear();
	belt_grid_.clear();
	pipe_grid_.clear();
	wall_grid_.clear();
	cargo_rects_.clear();
	cargo_ghost_rects_.clear();
	cargo_tiles_.clear();
	cargo_ghost_tiles_.clear();
	cargo_left_.clear();
	dirty_belt_tiles_.clear();
	dirty_pipe_tiles_.clear();
	dirty_wall_tiles_.clear();
	dirty_cargo_rects_.clear();
	last_dirty_cargo_chunks_.clear();
	stamp_gen_.clear();
	stamp_cur_ = 0;
}

void WorldStoreNative::add_cargo_rect_tiles(const CargoRect &rect, int32_t delta) {
	auto &tiles = rect.ghost ? cargo_ghost_tiles_ : cargo_tiles_;
	for (int32_t y = rect.y0; y < rect.y1; ++y) {
		for (int32_t x = rect.x0; x < rect.x1; ++x) {
			uint64_t k = pack_i32(x, y);
			auto it = tiles.find(k);
			if (delta > 0) {
				if (it == tiles.end()) {
					tiles.emplace(k, delta);
				} else {
					it->second += delta;
				}
			} else if (it != tiles.end()) {
				it->second += delta;
				if (it->second <= 0) {
					tiles.erase(it);
				}
			}
		}
	}
}

void WorldStoreNative::detach_slot_grids(uint32_t slot, bool keep_cargo_left) {
	EntityEntry &e = slots_[slot];
	if (!e.active) {
		return;
	}

	// Pick grid
	if (e.pick_cx1 >= e.pick_cx0 && e.pick_cy1 >= e.pick_cy0) {
		for (int32_t cy = e.pick_cy0; cy <= e.pick_cy1; ++cy) {
			for (int32_t cx = e.pick_cx0; cx <= e.pick_cx1; ++cx) {
				uint64_t ck = pack_i32(cx, cy);
				auto it = pick_grid_.find(ck);
				if (it != pick_grid_.end()) {
					erase_slot_from_vec(it->second, slot);
					if (it->second.empty()) {
						pick_grid_.erase(it);
					}
				}
			}
		}
	}

	// Rail grid
	if (e.in_rail_grid) {
		for (int32_t cy = e.rail_cy0; cy <= e.rail_cy1; ++cy) {
			for (int32_t cx = e.rail_cx0; cx <= e.rail_cx1; ++cx) {
				uint64_t ck = pack_i32(cx, cy);
				auto it = rail_grid_.find(ck);
				if (it != rail_grid_.end()) {
					auto &vec = it->second;
					for (size_t i = vec.size(); i > 0; --i) {
						if (vec[i - 1].slot == slot) {
							vec[i - 1] = vec.back();
							vec.pop_back();
						}
					}
					if (vec.empty()) {
						rail_grid_.erase(it);
					}
				}
			}
		}
		e.in_rail_grid = false;
	}

	// Pipe grid
	if (e.in_pipe_grid) {
		uint64_t tk = pack_i32(e.tile_x, e.tile_y);
		auto it = pipe_grid_.find(tk);
		if (it != pipe_grid_.end() && it->second == slot) {
			pipe_grid_.erase(it);
			if (!keep_cargo_left) {
				dirty_pipe_tiles_.insert(tk);
			}
		}
		e.in_pipe_grid = false;
	}

	// Belt grid
	if (e.in_belt_grid) {
		for (uint8_t i = 0; i < e.belt_tile_count; ++i) {
			int32_t tx = (i == 0) ? e.belt_tx0 : e.belt_tx1;
			int32_t ty = (i == 0) ? e.belt_ty0 : e.belt_ty1;
			uint64_t tk = pack_i32(tx, ty);
			auto it = belt_grid_.find(tk);
			if (it != belt_grid_.end() && it->second == slot) {
				belt_grid_.erase(it);
				if (!keep_cargo_left) {
					dirty_belt_tiles_.insert(tk);
				}
			}
		}
		e.in_belt_grid = false;
	}

	// Wall grid
	if (e.in_wall_grid) {
		uint64_t tk = pack_i32(e.tile_x, e.tile_y);
		auto it = wall_grid_.find(tk);
		if (it != wall_grid_.end() && it->second == slot) {
			wall_grid_.erase(it);
			if (!keep_cargo_left) {
				dirty_wall_tiles_.insert(tk);
			}
		}
		e.in_wall_grid = false;
	}

	// Cargo grid
	if (e.in_cargo_grid || e.in_cargo_ghost_grid) {
		auto &rects = e.in_cargo_ghost_grid ? cargo_ghost_rects_ : cargo_rects_;
		auto it = rects.find(static_cast<uint64_t>(slot));
		if (it != rects.end()) {
			CargoRect cr = it->second;
			rects.erase(it);
			if (keep_cargo_left) {
				cargo_left_.push_back(cr);
			} else {
				add_cargo_rect_tiles(cr, -1);
				dirty_cargo_rects_.push_back(cr);
			}
		}
		e.in_cargo_grid = false;
		e.in_cargo_ghost_grid = false;
	}
}

void WorldStoreNative::attach_slot_grids(uint32_t slot) {
	EntityEntry &e = slots_[slot];
	const ProtoEntry *pe = find_proto(e.proto_id);
	if (pe == nullptr) {
		e.pick_cx0 = 0;
		e.pick_cy0 = 0;
		e.pick_cx1 = -1;
		e.pick_cy1 = -1;
		return;
	}

	// Pick rect & area
	const ProtoEntry *shape = pe;
	if ((pe->kind & PK_ENTITY_GHOST) != 0 && e.gh_proto_id > 0) {
		const ProtoEntry *inner = find_proto(e.gh_proto_id);
		if (inner != nullptr) {
			shape = inner;
		}
	}
	box_rect_into(shape->box_min_x, shape->box_min_y, shape->box_max_x, shape->box_max_y,
			e.pos_x, e.pos_y, e.dir, e.rect_x0, e.rect_y0, e.rect_x1, e.rect_y1);
	float area = (e.rect_x1 - e.rect_x0) * (e.rect_y1 - e.rect_y0);
	if ((pe->kind & PK_RESOURCE) != 0) {
		area += 1000.0f;
	} else if ((pe->kind & PK_TILE_GHOST) != 0) {
		area += 2000.0f;
	} else if ((pe->kind & PK_GROUND_PICK) != 0) {
		area += 500.0f;
	}
	e.pick_area = area;

	e.pick_cx0 = floor_cell(e.rect_x0, PICK_CELL);
	e.pick_cy0 = floor_cell(e.rect_y0, PICK_CELL);
	e.pick_cx1 = floor_cell(e.rect_x1, PICK_CELL);
	e.pick_cy1 = floor_cell(e.rect_y1, PICK_CELL);
	for (int32_t cy = e.pick_cy0; cy <= e.pick_cy1; ++cy) {
		for (int32_t cx = e.pick_cx0; cx <= e.pick_cx1; ++cx) {
			pick_grid_[pack_i32(cx, cy)].push_back(slot);
		}
	}

	// Rail grid
	if ((pe->kind & (PK_RAIL | PK_RAIL_RAMP)) != 0) {
		float reach = pe->rail_reach;
		e.rail_cx0 = floor_cell(e.pos_x - reach, RAIL_CELL);
		e.rail_cy0 = floor_cell(e.pos_y - reach, RAIL_CELL);
		e.rail_cx1 = floor_cell(e.pos_x + reach, RAIL_CELL);
		e.rail_cy1 = floor_cell(e.pos_y + reach, RAIL_CELL);
		RailCellEntry rce;
		rce.slot = slot;
		rce.dir = e.dir;
		rce.pos_x = e.pos_x;
		rce.pos_y = e.pos_y;
		if ((pe->kind & PK_RAIL_RAMP) != 0) {
			rce.kind = 2;
			rce.reach_sq = 0.0f;
		} else {
			rce.kind = ((pe->kind & PK_ELEVATED_RAIL) != 0) ? 1 : 0;
			rce.reach_sq = reach * reach;
		}
		for (int32_t cy = e.rail_cy0; cy <= e.rail_cy1; ++cy) {
			for (int32_t cx = e.rail_cx0; cx <= e.rail_cx1; ++cx) {
				rail_grid_[pack_i32(cx, cy)].push_back(rce);
			}
		}
		e.in_rail_grid = true;
	}

	// Join tile grids
	bool is_ghost = (e.flags & EF_GHOST) != 0;
	if (!is_ghost) {
		if ((pe->flags & PF_PIPE_ANY) != 0) {
			uint64_t tk = pack_i32(e.tile_x, e.tile_y);
			pipe_grid_[tk] = slot;
			e.in_pipe_grid = true;
			dirty_pipe_tiles_.insert(tk);
		}
		if ((pe->flags & PF_BELT) != 0) {
			int32_t ax = floor_tile(static_cast<double>(e.pos_x) - 0.25);
			int32_t ay = floor_tile(static_cast<double>(e.pos_y) - 0.25);
			int32_t bx = floor_tile(static_cast<double>(e.pos_x) + 0.25);
			int32_t by = floor_tile(static_cast<double>(e.pos_y) + 0.25);
			e.belt_tx0 = ax;
			e.belt_ty0 = ay;
			if (ax == bx && ay == by) {
				e.belt_tile_count = 1;
				uint64_t tk0 = pack_i32(ax, ay);
				belt_grid_[tk0] = slot;
				dirty_belt_tiles_.insert(tk0);
			} else {
				e.belt_tile_count = 2;
				e.belt_tx1 = bx;
				e.belt_ty1 = by;
				uint64_t tk0 = pack_i32(ax, ay);
				uint64_t tk1 = pack_i32(bx, by);
				belt_grid_[tk0] = slot;
				belt_grid_[tk1] = slot;
				dirty_belt_tiles_.insert(tk0);
				dirty_belt_tiles_.insert(tk1);
			}
			e.in_belt_grid = true;
		}
		if ((pe->flags & PF_WALL_ANY) != 0) {
			uint64_t tk = pack_i32(e.tile_x, e.tile_y);
			wall_grid_[tk] = slot;
			e.in_wall_grid = true;
			dirty_wall_tiles_.insert(tk);
		}
		if ((pe->flags & PF_CARGO) != 0) {
			CargoRect cr;
			cr.x0 = static_cast<int32_t>(std::lround(static_cast<double>(e.pos_x) + pe->box_min_x));
			cr.y0 = static_cast<int32_t>(std::lround(static_cast<double>(e.pos_y) + pe->box_min_y));
			cr.x1 = static_cast<int32_t>(std::lround(static_cast<double>(e.pos_x) + pe->box_max_x));
			cr.y1 = static_cast<int32_t>(std::lround(static_cast<double>(e.pos_y) + pe->box_max_y));
			cr.chunk_x = e.chunk_x;
			cr.chunk_y = e.chunk_y;
			cr.id = e.id;
			cr.ghost = false;
			cargo_rects_[static_cast<uint64_t>(slot)] = cr;
			add_cargo_rect_tiles(cr, 1);
			dirty_cargo_rects_.push_back(cr);
			e.in_cargo_grid = true;
		}
	} else if (e.gh_proto_id > 0) {
		const ProtoEntry *gp = find_proto(e.gh_proto_id);
		if (gp != nullptr && (gp->flags & PF_CARGO) != 0) {
			CargoRect cr;
			cr.x0 = static_cast<int32_t>(std::lround(static_cast<double>(e.pos_x) + gp->box_min_x));
			cr.y0 = static_cast<int32_t>(std::lround(static_cast<double>(e.pos_y) + gp->box_min_y));
			cr.x1 = static_cast<int32_t>(std::lround(static_cast<double>(e.pos_x) + gp->box_max_x));
			cr.y1 = static_cast<int32_t>(std::lround(static_cast<double>(e.pos_y) + gp->box_max_y));
			cr.chunk_x = e.chunk_x;
			cr.chunk_y = e.chunk_y;
			cr.id = e.id;
			cr.ghost = true;
			cargo_ghost_rects_[static_cast<uint64_t>(slot)] = cr;
			add_cargo_rect_tiles(cr, 1);
			dirty_cargo_rects_.push_back(cr);
			e.in_cargo_ghost_grid = true;
		}
	}
}

void WorldStoreNative::release_slot(uint32_t slot, bool keep_cargo_left) {
	detach_slot_grids(slot, keep_cargo_left);
	EntityEntry &e = slots_[slot];
	e.active = false;
	e.id = 0;
	free_slots_.push_back(slot);
}

int64_t WorldStoreNative::upsert_entity(int64_t id, int32_t proto_id, int32_t fx, int32_t fy, int32_t dir,
		int32_t gh_proto_id, int64_t extra_flags, int32_t pipe_mask) {
	if (id == 0) {
		return 0;
	}
	uint32_t slot = 0;
	auto existing = id_to_slot_.find(id);
	if (existing != id_to_slot_.end()) {
		slot = existing->second;
		EntityEntry &old = slots_[slot];
		int32_t old_cx = old.chunk_x;
		int32_t old_cy = old.chunk_y;
		detach_slot_grids(slot, false);
		int32_t new_cx = floor_div_chunk(static_cast<double>(fx) / 256.0);
		int32_t new_cy = floor_div_chunk(static_cast<double>(fy) / 256.0);
		if (old_cx != new_cx || old_cy != new_cy) {
			uint64_t ock = pack_i32(old_cx, old_cy);
			auto cit = chunk_buckets_.find(ock);
			if (cit != chunk_buckets_.end()) {
				erase_slot_from_vec(cit->second, slot);
				if (cit->second.empty()) {
					chunk_buckets_.erase(cit);
				}
			}
			chunk_buckets_[pack_i32(new_cx, new_cy)].push_back(slot);
		}
	} else {
		if (!free_slots_.empty()) {
			slot = free_slots_.back();
			free_slots_.pop_back();
		} else {
			slot = static_cast<uint32_t>(slots_.size());
			slots_.emplace_back();
		}
		id_to_slot_[id] = slot;
		int32_t new_cx = floor_div_chunk(static_cast<double>(fx) / 256.0);
		int32_t new_cy = floor_div_chunk(static_cast<double>(fy) / 256.0);
		chunk_buckets_[pack_i32(new_cx, new_cy)].push_back(slot);
	}

	EntityEntry &e = slots_[slot];
	e.active = true;
	e.id = id;
	e.proto_id = proto_id;
	e.gh_proto_id = gh_proto_id;
	e.fx = fx;
	e.fy = fy;
	e.pos_x = static_cast<float>(static_cast<double>(fx) / 256.0);
	e.pos_y = static_cast<float>(static_cast<double>(fy) / 256.0);
	e.dir = dir;
	// (from the fixed-point place, as the bucket above: float32 pos_x can round onto the next chunk's edge)
	e.chunk_x = floor_div_chunk(static_cast<double>(fx) / 256.0);
	e.chunk_y = floor_div_chunk(static_cast<double>(fy) / 256.0);
	e.tile_x = floor_tile(e.pos_x);
	e.tile_y = floor_tile(e.pos_y);
	e.flags = static_cast<uint32_t>(extra_flags);
	e.has_pc = (pipe_mask >= 0);
	e.pipe_mask = (pipe_mask >= 0) ? static_cast<uint8_t>(pipe_mask & 0xff) : 0;
	e.pipe_window = 0;
	e.has_wc = false;
	e.wall_mask = 0;
	e.wall_gmask = 0;
	e.belt_ends = 0;
	e.has_cb = false;
	e.cargo_mask = 0;
	e.in_belt_grid = false;
	e.in_pipe_grid = false;
	e.in_wall_grid = false;
	e.in_cargo_grid = false;
	e.in_cargo_ghost_grid = false;
	e.in_rail_grid = false;

	attach_slot_grids(slot);
	return id;
}

bool WorldStoreNative::remove_entity(int64_t id) {
	auto it = id_to_slot_.find(id);
	if (it == id_to_slot_.end()) {
		return false;
	}
	uint32_t slot = it->second;
	id_to_slot_.erase(it);
	const EntityEntry &e = slots_[slot];
	uint64_t ck = pack_i32(e.chunk_x, e.chunk_y);
	auto cit = chunk_buckets_.find(ck);
	if (cit != chunk_buckets_.end()) {
		erase_slot_from_vec(cit->second, slot);
		if (cit->second.empty()) {
			chunk_buckets_.erase(cit);
		}
	}
	release_slot(slot, false);
	return true;
}

void WorldStoreNative::set_entity_hidden(int64_t id, bool hidden) {
	auto it = id_to_slot_.find(id);
	if (it == id_to_slot_.end()) {
		return;
	}
	EntityEntry &e = slots_[it->second];
	if (hidden) {
		e.flags |= EF_HIDDEN;
	} else {
		e.flags &= ~EF_HIDDEN;
	}
}

void WorldStoreNative::set_entity_pipe_mask(int64_t id, int32_t pipe_mask) {
	auto it = id_to_slot_.find(id);
	if (it == id_to_slot_.end()) {
		return;
	}
	EntityEntry &e = slots_[it->second];
	if (pipe_mask >= 0) {
		e.has_pc = true;
		e.pipe_mask = static_cast<uint8_t>(pipe_mask & 0xff);
	} else {
		e.has_pc = false;
		e.pipe_mask = 0;
	}
}

void WorldStoreNative::unload_chunk(int32_t cx, int32_t cy, bool keep_cargo_left) {
	uint64_t ck = pack_i32(cx, cy);
	auto cit = chunk_buckets_.find(ck);
	if (cit == chunk_buckets_.end()) {
		return;
	}
	std::vector<uint32_t> bucket = std::move(cit->second);
	chunk_buckets_.erase(cit);
	for (uint32_t slot : bucket) {
		if (slot < slots_.size() && slots_[slot].active) {
			id_to_slot_.erase(slots_[slot].id);
			release_slot(slot, keep_cargo_left);
		}
	}
}

void WorldStoreNative::clear_chunk_cargo_left(int32_t cx, int32_t cy) {
	for (size_t i = cargo_left_.size(); i > 0; --i) {
		const CargoRect &cr = cargo_left_[i - 1];
		if (cr.chunk_x == cx && cr.chunk_y == cy) {
			CargoRect removed = cr;
			cargo_left_[i - 1] = cargo_left_.back();
			cargo_left_.pop_back();
			add_cargo_rect_tiles(removed, -1);
			dirty_cargo_rects_.push_back(removed);
		}
	}
}

void WorldStoreNative::remove_cargo_left(int64_t id) {
	for (size_t i = cargo_left_.size(); i > 0; --i) {
		if (cargo_left_[i - 1].id == id) {
			CargoRect removed = cargo_left_[i - 1];
			cargo_left_[i - 1] = cargo_left_.back();
			cargo_left_.pop_back();
			add_cargo_rect_tiles(removed, -1);
			dirty_cargo_rects_.push_back(removed);
		}
	}
}

int32_t WorldStoreNative::entity_count() const {
	return static_cast<int32_t>(id_to_slot_.size());
}

int32_t WorldStoreNative::chunk_count() const {
	return static_cast<int32_t>(chunk_buckets_.size());
}

PackedInt64Array WorldStoreNative::chunk_entities(int32_t cx, int32_t cy) const {
	PackedInt64Array out;
	auto cit = chunk_buckets_.find(pack_i32(cx, cy));
	if (cit == chunk_buckets_.end()) {
		return out;
	}
	const std::vector<uint32_t> &bucket = cit->second;
	out.resize(static_cast<int64_t>(bucket.size()));
	int64_t *w = out.ptrw();
	for (size_t i = 0; i < bucket.size(); ++i) {
		w[i] = slots_[bucket[i]].id;
	}
	return out;
}

PackedInt32Array WorldStoreNative::chunk_things(int32_t cx, int32_t cy, const PackedInt32Array &protos) const {
	PackedInt32Array out;
	auto cit = chunk_buckets_.find(pack_i32(cx, cy));
	if (cit == chunk_buckets_.end() || protos.is_empty()) {
		return out;
	}
	std::vector<int32_t> wanted(protos.ptr(), protos.ptr() + protos.size());
	std::sort(wanted.begin(), wanted.end());
	for (uint32_t slot : cit->second) {
		const EntityEntry &e = slots_[slot];
		if (!e.active || (e.flags & EF_HIDDEN) != 0 || !std::binary_search(wanted.begin(), wanted.end(), e.proto_id)) {
			continue;
		}
		out.push_back(e.proto_id);
		out.push_back(e.fx);
		out.push_back(e.fy);
		out.push_back(e.dir);
	}
	return out;
}

PackedInt32Array WorldStoreNative::nearest_things(const PackedInt32Array &places, const PackedInt32Array &protos, int32_t reach) const {
	PackedInt32Array out;
	const int64_t n = places.size() / 2;
	out.resize(n * 3);
	out.fill(0);
	std::vector<int32_t> wanted(protos.ptr(), protos.ptr() + protos.size());
	std::sort(wanted.begin(), wanted.end());
	const int32_t *at = places.ptr();
	int32_t *w = out.ptrw();
	const auto chunk_of = [](int32_t fixed) { return static_cast<int32_t>(std::floor(fixed / 8192.0)); };
	for (int64_t i = 0; i < n; ++i) {
		const int32_t x = at[i * 2];
		const int32_t y = at[i * 2 + 1];
		int64_t near = static_cast<int64_t>(reach) * reach;
		for (int32_t cy = chunk_of(y - reach); cy <= chunk_of(y + reach); ++cy) {
			for (int32_t cx = chunk_of(x - reach); cx <= chunk_of(x + reach); ++cx) {
				auto cit = chunk_buckets_.find(pack_i32(cx, cy));
				if (cit == chunk_buckets_.end()) {
					continue;
				}
				for (uint32_t slot : cit->second) {
					const EntityEntry &e = slots_[slot];
					const int64_t dx = e.fx - x;
					const int64_t dy = e.fy - y;
					const int64_t d = dx * dx + dy * dy;
					if (d < near && e.active && (e.flags & EF_HIDDEN) == 0 && std::binary_search(wanted.begin(), wanted.end(), e.proto_id)) {
						near = d;
						w[i * 3] = e.proto_id;
						w[i * 3 + 1] = e.fx;
						w[i * 3 + 2] = e.fy;
					}
				}
			}
		}
	}
	return out;
}

// --- Spatial Queries & Pickers ------------------------------------------------------------------

uint32_t WorldStoreNative::next_stamp() const {
	if (stamp_gen_.size() < slots_.size()) {
		stamp_gen_.resize(slots_.size(), 0);
	}
	stamp_cur_++;
	if (stamp_cur_ == 0) {
		std::fill(stamp_gen_.begin(), stamp_gen_.end(), 0);
		stamp_cur_ = 1;
	}
	return stamp_cur_;
}

float WorldStoreNative::slot_height(const EntityEntry &e) const {
	const ProtoEntry *pe = find_proto(e.proto_id);
	if (pe == nullptr || (pe->kind & PK_HIDDEN) != 0) {
		return 0.0f;
	}
	if ((pe->kind & PK_ENTITY_GHOST) != 0 && e.gh_proto_id > 0) {
		const ProtoEntry *inner = find_proto(e.gh_proto_id);
		if (inner != nullptr) {
			pe = inner;
		}
	}
	if ((pe->kind & (PK_RESOURCE | PK_TILE_GHOST)) != 0) {
		return static_cast<float>(AIM_FLAT);
	}
	if ((pe->kind & PK_REMNANT) != 0) {
		return static_cast<float>(AIM_REMNANT);
	}
	return pe->model_height >= 0.0f ? pe->model_height : pe->fallback_height;
}

double WorldStoreNative::entity_height(int64_t id) const {
	auto it = id_to_slot_.find(id);
	if (it == id_to_slot_.end()) {
		return 0.0;
	}
	return static_cast<double>(slot_height(slots_[it->second]));
}

int64_t WorldStoreNative::pick_point(double x, double z) const {
	int32_t cx = floor_cell(x, PICK_CELL);
	int32_t cy = floor_cell(z, PICK_CELL);
	auto it = pick_grid_.find(pack_i32(cx, cy));
	if (it == pick_grid_.end()) {
		return 0;
	}
	int64_t best_id = 0;
	double best_area = std::numeric_limits<double>::infinity();
	for (uint32_t slot : it->second) {
		const EntityEntry &e = slots_[slot];
		if (!e.active || (e.flags & EF_HIDDEN) != 0) {
			continue;
		}
		if (rect_has_point(e.rect_x0, e.rect_y0, e.rect_x1, e.rect_y1, x, z)) {
			double area = static_cast<double>(e.pick_area);
			if (area < best_area) {
				best_area = area;
				best_id = e.id;
			}
		}
	}
	return best_id;
}

PackedInt64Array WorldStoreNative::recs_at(double x, double z) const {
	PackedInt64Array out;
	int32_t cx = floor_cell(x, PICK_CELL);
	int32_t cy = floor_cell(z, PICK_CELL);
	auto it = pick_grid_.find(pack_i32(cx, cy));
	if (it == pick_grid_.end()) {
		return out;
	}
	for (uint32_t slot : it->second) {
		const EntityEntry &e = slots_[slot];
		if (!e.active || (e.flags & EF_HIDDEN) != 0) {
			continue;
		}
		if (rect_has_point(e.rect_x0, e.rect_y0, e.rect_x1, e.rect_y1, x, z)) {
			out.append(e.id);
		}
	}
	return out;
}

PackedInt64Array WorldStoreNative::entities_overlapping(double x0, double y0, double x1, double y1) const {
	PackedInt64Array out;
	if (x1 <= x0 || y1 <= y0) {
		return out;
	}
	int32_t cx0 = floor_cell(x0, PICK_CELL);
	int32_t cy0 = floor_cell(y0, PICK_CELL);
	int32_t cx1 = floor_cell(x1, PICK_CELL);
	int32_t cy1 = floor_cell(y1, PICK_CELL);
	uint32_t gen = next_stamp();
	for (int32_t cy = cy0; cy <= cy1; ++cy) {
		for (int32_t cx = cx0; cx <= cx1; ++cx) {
			auto it = pick_grid_.find(pack_i32(cx, cy));
			if (it == pick_grid_.end()) {
				continue;
			}
			for (uint32_t slot : it->second) {
				if (stamp_gen_[slot] == gen) {
					continue;
				}
				stamp_gen_[slot] = gen;
				const EntityEntry &e = slots_[slot];
				if (!e.active || (e.flags & EF_HIDDEN) != 0) {
					continue;
				}
				if (e.rect_x1 <= e.rect_x0 || e.rect_y1 <= e.rect_y0) {
					continue;
				}
				if (static_cast<double>(e.rect_x0) < x1 && static_cast<double>(e.rect_x1) > x0 &&
						static_cast<double>(e.rect_y0) < y1 && static_cast<double>(e.rect_y1) > y0) {
					out.append(e.id);
				}
			}
		}
	}
	return out;
}

Array WorldStoreNative::pick_ray(const Vector3 &from, const Vector3 &dir_in, double limit,
		const Callable &ground_height_cb) {
	Array out;
	if (limit <= 0.0) {
		return out;
	}
	double len_sq = static_cast<double>(dir_in.x) * dir_in.x +
			static_cast<double>(dir_in.y) * dir_in.y +
			static_cast<double>(dir_in.z) * dir_in.z;
	if (len_sq <= 1e-18) {
		return out;
	}
	Vector3 dir = dir_in.normalized();
	double ox = from.x;
	double oz = from.z;
	double fx = dir.x;
	double fz = dir.z;
	double flat_len = std::sqrt(fx * fx + fz * fz);

	int32_t cell_x = floor_cell(ox, PICK_CELL);
	int32_t cell_z = floor_cell(oz, PICK_CELL);
	int32_t step_x = (fx > 0.0) ? 1 : -1;
	int32_t step_z = (fz > 0.0) ? 1 : -1;

	double t_next_x = std::numeric_limits<double>::infinity();
	double t_next_z = std::numeric_limits<double>::infinity();
	double t_delta_x = std::numeric_limits<double>::infinity();
	double t_delta_z = std::numeric_limits<double>::infinity();
	if (std::abs(fx) > 1e-6) {
		t_delta_x = PICK_CELL / std::abs(fx);
		t_next_x = (static_cast<double>(cell_x + (fx > 0.0 ? 1 : 0)) * PICK_CELL - ox) / fx;
	}
	if (std::abs(fz) > 1e-6) {
		t_delta_z = PICK_CELL / std::abs(fz);
		t_next_z = (static_cast<double>(cell_z + (fz > 0.0 ? 1 : 0)) * PICK_CELL - oz) / fz;
	}

	uint32_t gen = next_stamp();
	bool has_ground_cb = ground_height_cb.is_valid();
	uint32_t best_slot = std::numeric_limits<uint32_t>::max();
	double best_t = limit;
	double best_area = std::numeric_limits<double>::infinity();
	Vector3 best_normal;

	double t_cell = 0.0;
	int32_t cells = 0;
	int32_t max_cells = static_cast<int32_t>(limit * flat_len / PICK_CELL) * 2 + 4;

	while (t_cell <= best_t + AIM_TIE && cells < max_cells) {
		cells++;
		auto it = pick_grid_.find(pack_i32(cell_x, cell_z));
		if (it != pick_grid_.end()) {
			for (uint32_t slot : it->second) {
				if (stamp_gen_[slot] == gen) {
					continue;
				}
				stamp_gen_[slot] = gen;
				const EntityEntry &e = slots_[slot];
				if (!e.active || (e.flags & EF_HIDDEN) != 0) {
					continue;
				}
				if ((e.rect_x1 - e.rect_x0) < 0.01f || (e.rect_y1 - e.rect_y0) < 0.01f) {
					continue;
				}
				float top = slot_height(e);
				if (top <= 0.0f) {
					continue;
				}
				double base = 0.0;
				if (has_ground_cb) {
					base = double(ground_height_cb.call(static_cast<double>(e.pos_x), static_cast<double>(e.pos_y)));
				}
				double hit_t = 0.0;
				Vector3 hit_normal;
				if (!ray_box(from, dir, e.rect_x0, base, e.rect_y0,
						e.rect_x1, base + static_cast<double>(top), e.rect_y1,
						hit_t, hit_normal)) {
					continue;
				}
				double area = static_cast<double>(e.pick_area);
				bool better = (best_slot == std::numeric_limits<uint32_t>::max())
						? (hit_t <= limit)
						: (hit_t < best_t - AIM_TIE || (hit_t <= best_t + AIM_TIE && area < best_area));
				if (better) {
					best_slot = slot;
					best_t = hit_t;
					best_area = area;
					best_normal = hit_normal;
				}
			}
		}
		if (t_next_x < t_next_z) {
			t_cell = t_next_x;
			t_next_x += t_delta_x;
			cell_x += step_x;
		} else {
			t_cell = t_next_z;
			t_next_z += t_delta_z;
			cell_z += step_z;
		}
	}

	if (best_slot == std::numeric_limits<uint32_t>::max()) {
		return out;
	}
	const EntityEntry &best = slots_[best_slot];
	out.resize(5);
	out[0] = best.id;
	out[1] = best_t;
	out[2] = from + dir * static_cast<real_t>(best_t);
	out[3] = best_normal;
	out[4] = Rect2(best.rect_x0, best.rect_y0, best.rect_x1 - best.rect_x0, best.rect_y1 - best.rect_y0);
	return out;
}

double WorldStoreNative::stand_height_at(double x, double z, int32_t mode) const {
	int32_t cx = floor_cell(x, PICK_CELL);
	int32_t cy = floor_cell(z, PICK_CELL);
	auto it = pick_grid_.find(pack_i32(cx, cy));
	if (it == pick_grid_.end()) {
		return 0.0;
	}
	uint32_t req_kind = (mode == 1) ? PK_WALK_BELT : PK_WALK_ON;
	double best = 0.0;
	for (uint32_t slot : it->second) {
		const EntityEntry &e = slots_[slot];
		if (!e.active || (e.flags & EF_HIDDEN) != 0) {
			continue;
		}
		if (!rect_has_point(e.rect_x0, e.rect_y0, e.rect_x1, e.rect_y1, x, z)) {
			continue;
		}
		const ProtoEntry *pe = find_proto(e.proto_id);
		if (pe == nullptr || (pe->kind & req_kind) == 0) {
			continue;
		}
		double h = static_cast<double>(slot_height(e));
		if (h > best) {
			best = h;
		}
	}
	return best;
}

double WorldStoreNative::rail_height(double x, double z, double was, double elevated_track, double elevation) const {
	int32_t cx = floor_cell(x, RAIL_CELL);
	int32_t cy = floor_cell(z, RAIL_CELL);
	auto it = rail_grid_.find(pack_i32(cx, cy));
	if (it == rail_grid_.end()) {
		return was;
	}
	bool ground = false;
	bool elevated = false;
	for (const RailCellEntry &rce : it->second) {
		if (rce.kind == 2) {
			double a = static_cast<double>(rce.dir) / 16.0 * kTau;
			double ux = std::sin(a);
			double uy = -std::cos(a);
			double dx = x - static_cast<double>(rce.pos_x);
			double dy = z - static_cast<double>(rce.pos_y);
			double along = dx * ux + dy * uy;
			double perp = dx * (-uy) + dy * ux;
			if (std::abs(along) <= RAMP_LENGTH * 0.5 && std::abs(perp) < 1.0) {
				double t = std::clamp(along / RAMP_LENGTH + 0.5, 0.0, 1.0);
				t = std::clamp((t - 0.04) / 0.8, 0.0, 1.0);
				return elevation * (0.4 * t + 0.6 * t * t * (3.0 - 2.0 * t));
			}
		} else {
			double dx = x - static_cast<double>(rce.pos_x);
			double dy = z - static_cast<double>(rce.pos_y);
			if (dx * dx + dy * dy <= static_cast<double>(rce.reach_sq)) {
				if (rce.kind == 1) {
					elevated = true;
				} else {
					ground = true;
				}
			}
		}
	}
	if (elevated && (!ground || was > elevated_track * 0.5)) {
		return elevated_track;
	}
	if (ground) {
		return 0.0;
	}
	return was;
}

// --- Neighbour-Join Solver ----------------------------------------------------------------------

void WorldStoreNative::set_belt_ends_enabled(bool enabled) {
	belt_ends_enabled_ = enabled;
}

bool WorldStoreNative::belt_fed_at(const EntityEntry &r, int32_t tx, int32_t ty) const {
	auto it = belt_grid_.find(pack_i32(tx, ty));
	if (it == belt_grid_.end()) {
		return false;
	}
	const EntityEntry &back = slots_[it->second];
	if (!back.active || &back == &r || back.dir != r.dir) {
		return false;
	}
	const ProtoEntry *bp = find_proto(back.proto_id);
	if (bp == nullptr) {
		return false;
	}
	if ((bp->flags & PF_BELT_UNDER) != 0) {
		return (back.flags & EF_BELT_OUT) != 0;
	}
	return true;
}

bool WorldStoreNative::belt_taken_at(const EntityEntry &r, int32_t tx, int32_t ty) const {
	auto it = belt_grid_.find(pack_i32(tx, ty));
	if (it == belt_grid_.end()) {
		return false;
	}
	const EntityEntry &front = slots_[it->second];
	if (!front.active || &front == &r) {
		return false;
	}
	const ProtoEntry *fp = find_proto(front.proto_id);
	if (fp == nullptr) {
		return false;
	}
	if (front.dir == r.dir) {
		if ((fp->flags & PF_BELT_UNDER) != 0) {
			return (front.flags & EF_BELT_OUT) == 0;
		}
		return true;
	}
	if ((fp->kind & PK_TRANSPORT_BELT) == 0) {
		return false;
	}
	if ((front.flags & EF_BELT_LEFT) != 0) {
		return front.dir == posmod_i(r.dir + 12, 16);
	}
	if ((front.flags & EF_BELT_RIGHT) != 0) {
		return front.dir == posmod_i(r.dir + 4, 16);
	}
	return false;
}

uint8_t WorldStoreNative::compute_belt_ends_for(const EntityEntry &e) const {
	const ProtoEntry *pe = find_proto(e.proto_id);
	if (pe == nullptr || (pe->flags & PF_BELT_CAPPED) == 0) {
		return 0;
	}
	int32_t d4 = (e.dir >> 2) & 3;
	int32_t sx = kPipeStepX[d4];
	int32_t sy = kPipeStepY[d4];
	bool is_under = (pe->flags & PF_BELT_UNDER) != 0;
	bool is_out = is_under && ((e.flags & EF_BELT_OUT) != 0);
	bool is_in = is_under && !is_out;
	bool starts = !is_out && ((e.flags & (EF_BELT_LEFT | EF_BELT_RIGHT)) == 0);
	bool ends = !is_in;

	uint8_t mask = 0;
	for (uint8_t i = 0; i < e.belt_tile_count; ++i) {
		int32_t tx = (i == 0) ? e.belt_tx0 : e.belt_tx1;
		int32_t ty = (i == 0) ? e.belt_ty0 : e.belt_ty1;
		if (starts && !belt_fed_at(e, tx - sx, ty - sy)) {
			mask |= static_cast<uint8_t>(1u << (2 * i));
		}
		if (ends && !belt_taken_at(e, tx + sx, ty + sy)) {
			mask |= static_cast<uint8_t>(2u << (2 * i));
		}
	}
	return mask;
}

bool WorldStoreNative::cargo_tile_covered(int32_t tx, int32_t ty, bool ghosts) const {
	uint64_t tk = pack_i32(tx, ty);
	if (cargo_tiles_.find(tk) != cargo_tiles_.end()) {
		return true;
	}
	if (ghosts && cargo_ghost_tiles_.find(tk) != cargo_ghost_tiles_.end()) {
		return true;
	}
	return false;
}

int64_t WorldStoreNative::compute_cargo_mask(int32_t x0, int32_t y0, int32_t x1, int32_t y1, bool ghosts) const {
	uint32_t cb = 0;
	for (int32_t k = 0; k < 4; ++k) {
		int32_t cx = x0 + (k % 2) * 2;
		int32_t cy = y0 + (k / 2) * 2;
		uint32_t mask = 0;
		for (int32_t b = 0; b < 8; ++b) {
			int32_t ax = cx + kCargoAroundX[b] * 2;
			int32_t ay = cy + kCargoAroundY[b] * 2;
			int32_t covered = 0;
			for (int32_t dy = 0; dy < 2; ++dy) {
				for (int32_t dx = 0; dx < 2; ++dx) {
					int32_t tx = ax + dx;
					int32_t ty = ay + dy;
					if ((tx >= x0 && tx < x1 && ty >= y0 && ty < y1) ||
							cargo_tile_covered(tx, ty, ghosts)) {
						covered++;
					}
				}
			}
			if (covered >= 2) {
				mask |= (1u << b);
			}
		}
		cb |= (mask << (8 * k));
	}
	return static_cast<int64_t>(cb);
}

void WorldStoreNative::solve_joins_internal(const Variant &dirty_chunks, std::vector<JoinDelta> &out_deltas) {
	out_deltas.clear();
	last_dirty_cargo_chunks_.clear();

	// If caller passed explicit dirty chunks, include their entities' tiles/rects.
	if (dirty_chunks.get_type() == Variant::ARRAY) {
		Array arr = dirty_chunks;
		for (int i = 0; i < arr.size(); ++i) {
			Variant v = arr[i];
			if (v.get_type() != Variant::VECTOR2I) {
				continue;
			}
			Vector2i c = v;
			auto cit = chunk_buckets_.find(pack_i32(c.x, c.y));
			if (cit == chunk_buckets_.end()) {
				continue;
			}
			for (uint32_t slot : cit->second) {
				const EntityEntry &e = slots_[slot];
				if (!e.active) {
					continue;
				}
				if (e.in_belt_grid) {
					dirty_belt_tiles_.insert(pack_i32(e.belt_tx0, e.belt_ty0));
					if (e.belt_tile_count > 1) {
						dirty_belt_tiles_.insert(pack_i32(e.belt_tx1, e.belt_ty1));
					}
				}
				if (e.in_pipe_grid) {
					dirty_pipe_tiles_.insert(pack_i32(e.tile_x, e.tile_y));
				}
				if (e.in_wall_grid) {
					dirty_wall_tiles_.insert(pack_i32(e.tile_x, e.tile_y));
				}
				if (e.in_cargo_grid) {
					auto rit = cargo_rects_.find(static_cast<uint64_t>(slot));
					if (rit != cargo_rects_.end()) {
						dirty_cargo_rects_.push_back(rit->second);
					}
				}
				if (e.in_cargo_ghost_grid) {
					auto rit = cargo_ghost_rects_.find(static_cast<uint64_t>(slot));
					if (rit != cargo_ghost_rects_.end()) {
						dirty_cargo_rects_.push_back(rit->second);
					}
				}
			}
		}
	} else if (dirty_chunks.get_type() == Variant::PACKED_INT32_ARRAY) {
		PackedInt32Array arr = dirty_chunks;
		const int32_t *ptr = arr.ptr();
		int64_t n = arr.size() / 2;
		for (int64_t i = 0; i < n; ++i) {
			auto cit = chunk_buckets_.find(pack_i32(ptr[i * 2], ptr[i * 2 + 1]));
			if (cit == chunk_buckets_.end()) {
				continue;
			}
			for (uint32_t slot : cit->second) {
				const EntityEntry &e = slots_[slot];
				if (!e.active) {
					continue;
				}
				if (e.in_belt_grid) {
					dirty_belt_tiles_.insert(pack_i32(e.belt_tx0, e.belt_ty0));
					if (e.belt_tile_count > 1) {
						dirty_belt_tiles_.insert(pack_i32(e.belt_tx1, e.belt_ty1));
					}
				}
				if (e.in_pipe_grid) {
					dirty_pipe_tiles_.insert(pack_i32(e.tile_x, e.tile_y));
				}
				if (e.in_wall_grid) {
					dirty_wall_tiles_.insert(pack_i32(e.tile_x, e.tile_y));
				}
				if (e.in_cargo_grid) {
					auto rit = cargo_rects_.find(static_cast<uint64_t>(slot));
					if (rit != cargo_rects_.end()) {
						dirty_cargo_rects_.push_back(rit->second);
					}
				}
				if (e.in_cargo_ghost_grid) {
					auto rit = cargo_ghost_rects_.find(static_cast<uint64_t>(slot));
					if (rit != cargo_ghost_rects_.end()) {
						dirty_cargo_rects_.push_back(rit->second);
					}
				}
			}
		}
	}

	if (dirty_belt_tiles_.empty() && dirty_pipe_tiles_.empty() &&
			dirty_wall_tiles_.empty() && dirty_cargo_rects_.empty()) {
		return;
	}

	uint32_t wall_gen = (!dirty_wall_tiles_.empty()) ? next_stamp() : 0;
	if (!dirty_wall_tiles_.empty()) {
		for (uint64_t tk : dirty_wall_tiles_) {
			int32_t tx = static_cast<int32_t>(tk >> 32);
			int32_t ty = static_cast<int32_t>(tk & 0xffffffffu);
			for (int32_t dy = -1; dy <= 1; ++dy) {
				for (int32_t dx = -1; dx <= 1; ++dx) {
					auto wit = wall_grid_.find(pack_i32(tx + dx, ty + dy));
					if (wit == wall_grid_.end()) {
						continue;
					}
					uint32_t slot = wit->second;
					if (stamp_gen_[slot] == wall_gen) {
						continue;
					}
					stamp_gen_[slot] = wall_gen;
					EntityEntry &e = slots_[slot];
					const ProtoEntry *pe = find_proto(e.proto_id);
					if (pe == nullptr || (pe->flags & PF_WALL) == 0) {
						continue;
					}
					uint8_t mask = 0;
					uint8_t gmask = 0;
					for (int32_t i = 0; i < 4; ++i) {
						auto oit = wall_grid_.find(pack_i32(e.tile_x + kPipeStepX[i], e.tile_y + kPipeStepY[i]));
						if (oit == wall_grid_.end()) {
							continue;
						}
						const EntityEntry &other = slots_[oit->second];
						const ProtoEntry *op = find_proto(other.proto_id);
						if (op == nullptr) {
							continue;
						}
						bool is_gate = (op->flags & PF_GATE) != 0;
						if (is_gate && ((posmod_i(other.dir, 16) / 4) % 2) != (i % 2)) {
							continue;
						}
						mask |= static_cast<uint8_t>(1u << i);
						if (is_gate) {
							gmask |= static_cast<uint8_t>(1u << i);
						}
					}
					if ((mask & 6u) == 6u) {
						auto cit = wall_grid_.find(pack_i32(e.tile_x + 1, e.tile_y + 1));
						if (cit != wall_grid_.end()) {
							const ProtoEntry *cp = find_proto(slots_[cit->second].proto_id);
							if (cp != nullptr && (cp->flags & PF_WALL) != 0) {
								mask |= 16u;
							}
						}
					}
					if (!e.has_wc || e.wall_mask != mask || e.wall_gmask != gmask) {
						e.has_wc = true;
						e.wall_mask = mask;
						e.wall_gmask = gmask;
						JoinDelta d;
						d.id = e.id;
						d.changed_bits = JOIN_WALL_CHANGED;
						d.wall_mask = mask;
						d.wall_gmask = gmask;
						out_deltas.push_back(d);
					}
				}
			}
		}
		dirty_wall_tiles_.clear();
	}

	if (!dirty_belt_tiles_.empty()) {
		if (belt_ends_enabled_) {
			uint32_t belt_gen = next_stamp();
			auto check_belt_tile = [&](int32_t bx, int32_t by) {
				auto bit = belt_grid_.find(pack_i32(bx, by));
				if (bit == belt_grid_.end()) {
					return;
				}
				uint32_t slot = bit->second;
				if (stamp_gen_[slot] == belt_gen) {
					return;
				}
				stamp_gen_[slot] = belt_gen;
				EntityEntry &e = slots_[slot];
				const ProtoEntry *pe = find_proto(e.proto_id);
				if (pe == nullptr || (pe->flags & PF_BELT_CAPPED) == 0) {
					return;
				}
				uint8_t mask = compute_belt_ends_for(e);
				if (e.belt_ends != mask) {
					e.belt_ends = mask;
					JoinDelta d;
					d.id = e.id;
					d.changed_bits = JOIN_BELT_CHANGED;
					d.belt_ends = mask;
					out_deltas.push_back(d);
				}
			};
			for (uint64_t tk : dirty_belt_tiles_) {
				int32_t tx = static_cast<int32_t>(tk >> 32);
				int32_t ty = static_cast<int32_t>(tk & 0xffffffffu);
				check_belt_tile(tx, ty);
				for (int32_t i = 0; i < 4; ++i) {
					check_belt_tile(tx + kPipeStepX[i], ty + kPipeStepY[i]);
				}
			}
		}
		dirty_belt_tiles_.clear();
	}

	if (!dirty_pipe_tiles_.empty()) {
		uint32_t pipe_gen = next_stamp();
		auto check_pipe_tile = [&](int32_t px, int32_t py) {
			auto pit = pipe_grid_.find(pack_i32(px, py));
			if (pit == pipe_grid_.end()) {
				return;
			}
			uint32_t slot = pit->second;
			if (stamp_gen_[slot] == pipe_gen) {
				return;
			}
			stamp_gen_[slot] = pipe_gen;
			EntityEntry &e = slots_[slot];
			const ProtoEntry *pe = find_proto(e.proto_id);
			if (pe == nullptr) {
				return;
			}
			int64_t cbits = 0;
			int32_t out_pc = -1;
			int32_t out_pw = 0;
			if ((pe->flags & PF_PIPE_PLAIN) != 0 && ((e.tile_x + e.tile_y) & 1) == 0) {
				if (e.pipe_window != 1) {
					e.pipe_window = 1;
					cbits |= JOIN_PIPE_WINDOW_CHANGED;
					out_pw = 1;
				}
			}
			if ((e.flags & EF_PC_MOD) == 0) {
				bool heat = (pe->flags & PF_PIPE_HEAT) != 0;
				if (heat || (pe->flags & PF_PIPE_FLUID) != 0) {
					uint8_t mask = 0;
					for (int32_t i = 0; i < 4; ++i) {
						auto oit = pipe_grid_.find(pack_i32(e.tile_x + kPipeStepX[i], e.tile_y + kPipeStepY[i]));
						if (oit == pipe_grid_.end()) {
							continue;
						}
						const EntityEntry &other = slots_[oit->second];
						const ProtoEntry *op = find_proto(other.proto_id);
						if (op == nullptr) {
							continue;
						}
						bool other_heat = (op->flags & PF_PIPE_HEAT) != 0;
						if (heat != other_heat) {
							continue;
						}
						if ((op->flags & PF_PIPE_GROUND) != 0 && other.dir != ((i + 2) % 4) * 4) {
							continue;
						}
						mask |= static_cast<uint8_t>(1u << i);
					}
					if (!e.has_pc || e.pipe_mask != mask) {
						e.has_pc = true;
						e.pipe_mask = mask;
						cbits |= JOIN_PIPE_MASK_CHANGED;
						out_pc = mask;
					}
				}
			}
			if (cbits != 0) {
				JoinDelta d;
				d.id = e.id;
				d.changed_bits = cbits;
				d.pipe_mask = out_pc;
				d.pipe_window = out_pw;
				out_deltas.push_back(d);
			}
		};
		for (uint64_t tk : dirty_pipe_tiles_) {
			int32_t tx = static_cast<int32_t>(tk >> 32);
			int32_t ty = static_cast<int32_t>(tk & 0xffffffffu);
			check_pipe_tile(tx, ty);
			for (int32_t i = 0; i < 4; ++i) {
				check_pipe_tile(tx + kPipeStepX[i], ty + kPipeStepY[i]);
			}
		}
		dirty_pipe_tiles_.clear();
	}

	if (!dirty_cargo_rects_.empty()) {
		std::unordered_set<uint64_t> seen_chunks;
		for (const CargoRect &r : dirty_cargo_rects_) {
			int32_t nx0 = r.x0 - 4;
			int32_t ny0 = r.y0 - 4;
			int32_t nx1 = r.x1 + 4;
			int32_t ny1 = r.y1 + 4;
			int32_t c_coords[4][2] = {
				{ floor_div_chunk(nx0), floor_div_chunk(ny0) },
				{ floor_div_chunk(nx1), floor_div_chunk(ny1) },
				{ floor_div_chunk(nx0), floor_div_chunk(ny1) },
				{ floor_div_chunk(nx1), floor_div_chunk(ny0) },
			};
			for (int k = 0; k < 4; ++k) {
				uint64_t ck = pack_i32(c_coords[k][0], c_coords[k][1]);
				if (seen_chunks.insert(ck).second) {
					last_dirty_cargo_chunks_.push_back(c_coords[k][0]);
					last_dirty_cargo_chunks_.push_back(c_coords[k][1]);
				}
			}
		}
		for (const auto &kv : cargo_rects_) {
			uint32_t slot = static_cast<uint32_t>(kv.first);
			const CargoRect &cr = kv.second;
			EntityEntry &e = slots_[slot];
			const ProtoEntry *pe = find_proto(e.proto_id);
			if (pe == nullptr || (pe->flags & PF_CARGO_BAY) == 0) {
				continue;
			}
			bool hit = false;
			for (const CargoRect &drect : dirty_cargo_rects_) {
				int32_t nx0 = drect.x0 - 4;
				int32_t ny0 = drect.y0 - 4;
				int32_t nx1 = drect.x1 + 4;
				int32_t ny1 = drect.y1 + 4;
				if (nx0 < cr.x1 && nx1 > cr.x0 && ny0 < cr.y1 && ny1 > cr.y0) {
					hit = true;
					break;
				}
			}
			if (!hit) {
				continue;
			}
			uint32_t cb = static_cast<uint32_t>(compute_cargo_mask(cr.x0, cr.y0, cr.x1, cr.y1, false));
			if (!e.has_cb || e.cargo_mask != cb) {
				e.has_cb = true;
				e.cargo_mask = cb;
				JoinDelta d;
				d.id = e.id;
				d.changed_bits = JOIN_CARGO_CHANGED;
				d.cargo_mask = static_cast<int64_t>(cb);
				out_deltas.push_back(d);
			}
		}
		dirty_cargo_rects_.clear();
	}
}

Array WorldStoreNative::compute_joins(const Variant &dirty_chunks) {
	std::vector<JoinDelta> deltas;
	solve_joins_internal(dirty_chunks, deltas);
	Array out;
	out.resize(static_cast<int64_t>(deltas.size()));
	for (size_t i = 0; i < deltas.size(); ++i) {
		const JoinDelta &d = deltas[i];
		Array row;
		row.resize(5);
		row[0] = d.id;
		row[1] = (d.changed_bits & JOIN_BELT_CHANGED) != 0 ? static_cast<int64_t>(d.belt_ends) : -1;
		row[2] = d.pipe_mask;
		row[3] = d.wall_mask;
		row[4] = d.cargo_mask;
		out[static_cast<int64_t>(i)] = row;
	}
	return out;
}

PackedInt64Array WorldStoreNative::compute_joins_packed(const Variant &dirty_chunks) {
	std::vector<JoinDelta> deltas;
	solve_joins_internal(dirty_chunks, deltas);
	PackedInt64Array out;
	out.resize(static_cast<int64_t>(deltas.size()) * 8);
	int64_t *w = out.ptrw();
	for (size_t i = 0; i < deltas.size(); ++i) {
		const JoinDelta &d = deltas[i];
		int64_t *p = w + i * 8;
		p[0] = d.id;
		p[1] = d.changed_bits;
		p[2] = static_cast<int64_t>(d.belt_ends);
		p[3] = static_cast<int64_t>(d.pipe_mask);
		p[4] = static_cast<int64_t>(d.wall_mask);
		p[5] = static_cast<int64_t>(d.wall_gmask);
		p[6] = static_cast<int64_t>(d.pipe_window);
		p[7] = d.cargo_mask;
	}
	return out;
}

PackedInt32Array WorldStoreNative::take_dirty_cargo_chunks() {
	PackedInt32Array out;
	out.resize(static_cast<int64_t>(last_dirty_cargo_chunks_.size()));
	if (!last_dirty_cargo_chunks_.empty()) {
		std::memcpy(out.ptrw(), last_dirty_cargo_chunks_.data(),
				last_dirty_cargo_chunks_.size() * sizeof(int32_t));
	}
	last_dirty_cargo_chunks_.clear();
	return out;
}

PackedInt64Array WorldStoreNative::unlink_pipes_around(int32_t tile_x, int32_t tile_y) {
	PackedInt64Array out;
	if (pipe_grid_.find(pack_i32(tile_x, tile_y)) != pipe_grid_.end()) {
		return out;
	}
	for (int32_t i = 0; i < 4; ++i) {
		auto it = pipe_grid_.find(pack_i32(tile_x + kPipeStepX[i], tile_y + kPipeStepY[i]));
		if (it == pipe_grid_.end()) {
			continue;
		}
		EntityEntry &other = slots_[it->second];
		if (!other.active || (other.flags & EF_PC_MOD) == 0) {
			continue;
		}
		uint8_t back = static_cast<uint8_t>(1u << ((i + 2) % 4));
		if ((other.pipe_mask & back) != 0) {
			other.pipe_mask &= static_cast<uint8_t>(~back);
			out.append(other.id);
			out.append(static_cast<int64_t>(other.pipe_mask));
		}
	}
	return out;
}

// --- Subscription Ring Diff & LOD Band Sweep ----------------------------------------------------

Dictionary WorldStoreNative::sub_ring_diff(const Vector2i &old_center, int32_t old_radius,
		const Vector2i &new_center, int32_t new_radius) const {
	PackedInt32Array entered;
	PackedInt32Array left;

	if (old_radius >= 0) {
		int32_t ox0 = old_center.x - old_radius;
		int32_t oy0 = old_center.y - old_radius;
		int32_t ox1 = old_center.x + old_radius;
		int32_t oy1 = old_center.y + old_radius;
		for (int32_t y = oy0; y <= oy1; ++y) {
			bool y_in_new = new_radius >= 0 && y >= new_center.y - new_radius && y <= new_center.y + new_radius;
			for (int32_t x = ox0; x <= ox1; ++x) {
				if (y_in_new && x >= new_center.x - new_radius && x <= new_center.x + new_radius) {
					x = new_center.x + new_radius; // jump over overlap
					continue;
				}
				left.append(x);
				left.append(y);
			}
		}
	}
	if (new_radius >= 0) {
		int32_t nx0 = new_center.x - new_radius;
		int32_t ny0 = new_center.y - new_radius;
		int32_t nx1 = new_center.x + new_radius;
		int32_t ny1 = new_center.y + new_radius;
		for (int32_t y = ny0; y <= ny1; ++y) {
			bool y_in_old = old_radius >= 0 && y >= old_center.y - old_radius && y <= old_center.y + old_radius;
			for (int32_t x = nx0; x <= nx1; ++x) {
				if (y_in_old && x >= old_center.x - old_radius && x <= old_center.x + old_radius) {
					x = old_center.x + old_radius; // jump over overlap
					continue;
				}
				entered.append(x);
				entered.append(y);
			}
		}
	}

	Dictionary res;
	res["entered"] = entered;
	res["left"] = left;
	return res;
}

Array WorldStoreNative::sub_shift_rows(const Vector2i &old_center, const Vector2i &new_center,
		int32_t radius, const Array &sub_rows) const {
	int32_t side = radius * 2 + 1;
	int32_t sx = new_center.x - old_center.x;
	int32_t sy = new_center.y - old_center.y;
	int32_t y_keep0 = std::max<int32_t>(0, sy);
	int32_t y_keep1 = std::min<int32_t>(side, side + sy);
	int32_t x_keep0 = std::max<int32_t>(0, sx);
	int32_t x_keep1 = std::min<int32_t>(side, side + sx);
	int32_t ox0 = old_center.x - radius;
	int32_t oy0 = old_center.y - radius;

	PackedInt32Array dropped;
	for (int32_t old_dy = 0; old_dy < side; ++old_dy) {
		if (old_dy >= sub_rows.size()) {
			break;
		}
		PackedByteArray row = sub_rows[old_dy];
		const uint8_t *rp = row.ptr();
		int32_t rlen = static_cast<int32_t>(row.size());
		if (old_dy < y_keep0 || old_dy >= y_keep1) {
			for (int32_t at = 0; at < rlen && at < side; ++at) {
				if (rp[at] == 1) {
					dropped.append(ox0 + at);
					dropped.append(oy0 + old_dy);
				}
			}
		} else {
			for (int32_t at = 0; at < x_keep0 && at < rlen; ++at) {
				if (rp[at] == 1) {
					dropped.append(ox0 + at);
					dropped.append(oy0 + old_dy);
				}
			}
			for (int32_t at = x_keep1; at < side && at < rlen; ++at) {
				if (rp[at] == 1) {
					dropped.append(ox0 + at);
					dropped.append(oy0 + old_dy);
				}
			}
		}
	}

	Array next_rows;
	next_rows.resize(side);
	for (int32_t new_dy = 0; new_dy < side; ++new_dy) {
		int32_t old_dy = new_dy + sy;
		PackedByteArray nrow;
		nrow.resize(side);
		uint8_t *wp = nrow.ptrw();
		std::memset(wp, 0, static_cast<size_t>(side));
		if (old_dy >= 0 && old_dy < side && old_dy < sub_rows.size()) {
			PackedByteArray orow = sub_rows[old_dy];
			const uint8_t *rp = orow.ptr();
			int32_t copy_len = std::min<int32_t>(side, static_cast<int32_t>(orow.size()));
			if (sx == 0) {
				std::memcpy(wp, rp, static_cast<size_t>(copy_len));
			} else if (sx > 0 && sx < copy_len) {
				std::memcpy(wp, rp + sx, static_cast<size_t>(copy_len - sx));
			} else if (sx < 0 && -sx < side) {
				int32_t avail = std::min<int32_t>(side + sx, copy_len);
				if (avail > 0) {
					std::memcpy(wp - sx, rp, static_cast<size_t>(avail));
				}
			}
		}
		next_rows[new_dy] = nrow;
	}

	Array out;
	out.resize(2);
	out[0] = dropped;
	out[1] = next_rows;
	return out;
}

PackedInt32Array WorldStoreNative::sub_prio_order(int32_t radius, int32_t sector, const Vector2i &lead, bool walk_mode) {
	if (radius < 0 || radius > 512) {
		return PackedInt32Array();
	}
	uint64_t key = (static_cast<uint64_t>(walk_mode ? 1 : 0) << 63) |
			(static_cast<uint64_t>(static_cast<uint16_t>(radius)) << 48) |
			(static_cast<uint64_t>(static_cast<uint16_t>(sector + 1)) << 32) |
			(static_cast<uint64_t>(static_cast<uint16_t>(lead.x + 32768)) << 16) |
			static_cast<uint64_t>(static_cast<uint16_t>(lead.y + 32768));
	auto it = prio_cache_.find(key);
	if (it != prio_cache_.end()) {
		return it->second;
	}

	int32_t side = radius * 2 + 1;
	struct CellRank {
		int64_t rank;
		int32_t idx;
		int32_t dx;
		int32_t dy;
	};
	std::vector<CellRank> cells;
	cells.reserve(static_cast<size_t>(side) * side);
	Vector2i fv = sector_vec(sector);
	int32_t idx = 0;
	for (int32_t dy = -radius; dy <= radius; ++dy) {
		for (int32_t dx = -radius; dx <= radius; ++dx) {
			int64_t r = chunk_rank_with_lead_i(dx, dy, fv.x, fv.y, lead.x, lead.y, walk_mode);
			cells.push_back({ r, idx++, dx, dy });
		}
	}
	std::sort(cells.begin(), cells.end(), [](const CellRank &a, const CellRank &b) {
		if (a.rank != b.rank) {
			return a.rank < b.rank;
		}
		return a.idx < b.idx;
	});

	PackedInt32Array out;
	out.resize(static_cast<int64_t>(cells.size()) * 2);
	int32_t *w = out.ptrw();
	for (size_t i = 0; i < cells.size(); ++i) {
		w[i * 2] = cells[i].dx;
		w[i * 2 + 1] = cells[i].dy;
	}
	if (prio_cache_.size() > 128) {
		prio_cache_.clear();
	}
	prio_cache_[key] = out;
	return out;
}

Array WorldStoreNative::sub_square_rows(const Vector2i &center, int32_t radius, const Array &row_grid) const {
	int32_t side = radius * 2 + 1;
	Array rows;
	for (int32_t dy = 0; dy < side && dy < row_grid.size(); ++dy) {
		PackedByteArray grid = row_grid[dy];
		const uint8_t *rp = grid.ptr();
		int32_t len = std::min<int32_t>(side, static_cast<int32_t>(grid.size()));
		Array row;
		int32_t at = 0;
		while (at < len) {
			while (at < len && rp[at] != 1) {
				at++;
			}
			if (at >= len) {
				break;
			}
			int32_t stop = at + 1;
			while (stop < len && rp[stop] != 0) {
				stop++;
			}
			if (row.is_empty()) {
				row.append(center.y - radius + dy);
			}
			row.append(center.x - radius + at);
			row.append(stop - at);
			at = stop;
		}
		if (!row.is_empty()) {
			rows.append(row);
		}
	}
	return rows;
}

Dictionary WorldStoreNative::lod_band_sweep(const Vector2i &center, int32_t lo, int32_t hi,
		int32_t start_ring, int32_t start_pos, int32_t max_cells,
		int32_t min_cx, int32_t max_cx, int32_t min_cy, int32_t max_cy) const {
	PackedInt32Array coords;
	int32_t ring = start_ring;
	int32_t pos = start_pos;
	if (ring < 0) {
		ring = lo;
		pos = 0;
	}
	int32_t emitted = 0;
	int32_t cap = (max_cells <= 0) ? 0x3fffffff : max_cells;

	while (ring >= 0 && ring < hi) {
		if (ring == 0) {
			if (center.x >= min_cx && center.x <= max_cx && center.y >= min_cy && center.y <= max_cy) {
				if (emitted >= cap) {
					break;
				}
				coords.append(center.x);
				coords.append(center.y);
				emitted++;
			}
			ring++;
			pos = 0;
			continue;
		}
		// Skip entire ring if disjoint from bounding box
		if (center.x + ring < min_cx || center.x - ring > max_cx ||
				center.y + ring < min_cy || center.y - ring > max_cy) {
			ring++;
			pos = 0;
			continue;
		}
		int32_t total = 8 * ring;
		int32_t horiz = 2 * ring + 1;
		int32_t vert = 2 * ring - 1;
		while (pos < total) {
			if (emitted >= cap) {
				break;
			}
			int32_t p = pos;
			int32_t dx = 0;
			int32_t dy = 0;
			if (p < horiz) {
				dx = p - ring;
				dy = -ring;
			} else {
				p -= horiz;
				if (p < horiz) {
					dx = p - ring;
					dy = ring;
				} else {
					p -= horiz;
					if (p < vert) {
						dx = -ring;
						dy = p - ring + 1;
					} else {
						p -= vert;
						dx = ring;
						dy = p - ring + 1;
					}
				}
			}
			pos++;
			int32_t cx = center.x + dx;
			int32_t cy = center.y + dy;
			if (cx >= min_cx && cx <= max_cx && cy >= min_cy && cy <= max_cy) {
				coords.append(cx);
				coords.append(cy);
				emitted++;
			}
		}
		if (pos >= total) {
			ring++;
			pos = 0;
		} else {
			break;
		}
	}

	if (ring >= hi) {
		ring = -1;
		pos = 0;
	}
	Dictionary res;
	res["coords"] = coords;
	res["ring"] = ring;
	res["ring_pos"] = pos;
	return res;
}

PackedInt32Array WorldStoreNative::lod_bands_due(const PackedFloat64Array &band_state, const Vector3 &at,
		double p, bool ortho, int32_t gen, int64_t now_msec, double high, int32_t reach) const {
	// band_state stride = 9: [lo, band_ring, at.x, at.y, at.z, band.p, band.ortho, band.gen, band.msec]
	PackedInt32Array out;
	int64_t n = band_state.size() / 9;
	const double *bs = band_state.ptr();
	for (int64_t k = 0; k < n; ++k) {
		const double *b = bs + k * 9;
		int32_t lo = static_cast<int32_t>(b[0]);
		int32_t ring = static_cast<int32_t>(b[1]);
		if (lo > reach && ring < 0) {
			continue;
		}
		bool b_ortho = b[6] >= 0.5;
		int32_t b_gen = static_cast<int32_t>(b[7]);
		int64_t b_msec = static_cast<int64_t>(b[8]);
		double b_p = b[5];
		bool due = false;
		if (b_ortho != ortho) {
			due = true;
		} else if (b_gen != gen && now_msec - b_msec >= LOD_GEN_MSEC) {
			due = true;
		} else {
			double moved = 0.0;
			if (b_p > 0.0) {
				moved = std::abs(p / b_p - 1.0);
			} else if (p != b_p) {
				due = true;
			}
			if (!due && !ortho) {
				double dx = static_cast<double>(at.x) - b[2];
				double dy = static_cast<double>(at.y) - b[3];
				double dz = static_cast<double>(at.z) - b[4];
				double dist = std::sqrt(dx * dx + dy * dy + dz * dz);
				double flat_d = std::max(static_cast<double>(lo - 1) * CHUNK_SIZE, 0.0);
				moved += dist / std::max(std::sqrt(flat_d * flat_d + high * high), 1.0);
			}
			if (!due && moved > LOD_LOOK_AGAIN) {
				due = true;
			}
		}
		if (due) {
			out.append(static_cast<int32_t>(k));
		}
	}
	return out;
}

void WorldStoreNative::_bind_methods() {
	BIND_CONSTANT(PF_REMNANT);
	BIND_CONSTANT(PF_PIPE_FLUID);
	BIND_CONSTANT(PF_PIPE_PLAIN);
	BIND_CONSTANT(PF_PIPE_GROUND);
	BIND_CONSTANT(PF_PIPE_HEAT);
	BIND_CONSTANT(PF_PIPE_ANY);
	BIND_CONSTANT(PF_BELT);
	BIND_CONSTANT(PF_BELT_CAPPED);
	BIND_CONSTANT(PF_BELT_UNDER);
	BIND_CONSTANT(PF_WALL);
	BIND_CONSTANT(PF_GATE);
	BIND_CONSTANT(PF_WALL_ANY);
	BIND_CONSTANT(PF_CARGO);
	BIND_CONSTANT(PF_CARGO_BAY);
	BIND_CONSTANT(PF_COMPUTED);

	BIND_CONSTANT(EF_HIDDEN);
	BIND_CONSTANT(EF_GHOST);
	BIND_CONSTANT(EF_TILE_GHOST);
	BIND_CONSTANT(EF_PC_MOD);
	BIND_CONSTANT(EF_BELT_OUT);
	BIND_CONSTANT(EF_BELT_LEFT);
	BIND_CONSTANT(EF_BELT_RIGHT);

	BIND_CONSTANT(JOIN_BELT_CHANGED);
	BIND_CONSTANT(JOIN_PIPE_MASK_CHANGED);
	BIND_CONSTANT(JOIN_PIPE_WINDOW_CHANGED);
	BIND_CONSTANT(JOIN_WALL_CHANGED);
	BIND_CONSTANT(JOIN_CARGO_CHANGED);

	ClassDB::bind_method(D_METHOD("clear_protos"), &WorldStoreNative::clear_protos);
	ClassDB::bind_method(D_METHOD("set_entity_proto", "id", "name", "type", "flags", "box_min", "box_max", "tile_size", "hidden", "remnant", "height"),
			&WorldStoreNative::set_entity_proto, DEFVAL(false), DEFVAL(false), DEFVAL(-1.0));
	ClassDB::bind_method(D_METHOD("set_entity_protos", "list"), &WorldStoreNative::set_entity_protos);
	ClassDB::bind_method(D_METHOD("set_proto_height", "id", "height"), &WorldStoreNative::set_proto_height);
	ClassDB::bind_method(D_METHOD("proto_count"), &WorldStoreNative::proto_count);
	ClassDB::bind_method(D_METHOD("get_pick_reach"), &WorldStoreNative::get_pick_reach);

	ClassDB::bind_method(D_METHOD("clear_entities"), &WorldStoreNative::clear_entities);
	ClassDB::bind_method(D_METHOD("upsert_entity", "id", "proto_id", "fx", "fy", "dir", "gh_proto_id", "extra_flags", "pipe_mask"),
			&WorldStoreNative::upsert_entity, DEFVAL(0), DEFVAL(0), DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("remove_entity", "id"), &WorldStoreNative::remove_entity);
	ClassDB::bind_method(D_METHOD("set_entity_hidden", "id", "hidden"), &WorldStoreNative::set_entity_hidden);
	ClassDB::bind_method(D_METHOD("set_entity_pipe_mask", "id", "pipe_mask"), &WorldStoreNative::set_entity_pipe_mask);
	ClassDB::bind_method(D_METHOD("unload_chunk", "cx", "cy", "keep_cargo_left"), &WorldStoreNative::unload_chunk, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("clear_chunk_cargo_left", "cx", "cy"), &WorldStoreNative::clear_chunk_cargo_left);
	ClassDB::bind_method(D_METHOD("remove_cargo_left", "id"), &WorldStoreNative::remove_cargo_left);
	ClassDB::bind_method(D_METHOD("entity_count"), &WorldStoreNative::entity_count);
	ClassDB::bind_method(D_METHOD("chunk_count"), &WorldStoreNative::chunk_count);
	ClassDB::bind_method(D_METHOD("chunk_entities", "cx", "cy"), &WorldStoreNative::chunk_entities);
	ClassDB::bind_method(D_METHOD("chunk_things", "cx", "cy", "protos"), &WorldStoreNative::chunk_things);
	ClassDB::bind_method(D_METHOD("nearest_things", "places", "protos", "reach"), &WorldStoreNative::nearest_things);

	ClassDB::bind_method(D_METHOD("pick_point", "x", "z"), &WorldStoreNative::pick_point);
	ClassDB::bind_method(D_METHOD("recs_at", "x", "z"), &WorldStoreNative::recs_at);
	ClassDB::bind_method(D_METHOD("entities_overlapping", "x0", "y0", "x1", "y1"), &WorldStoreNative::entities_overlapping);
	ClassDB::bind_method(D_METHOD("pick_ray", "from", "dir", "limit", "ground_height_cb"),
			&WorldStoreNative::pick_ray, DEFVAL(Callable()));
	ClassDB::bind_method(D_METHOD("entity_height", "id"), &WorldStoreNative::entity_height);
	ClassDB::bind_method(D_METHOD("stand_height_at", "x", "z", "mode"), &WorldStoreNative::stand_height_at, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("rail_height", "x", "z", "was", "elevated_track", "elevation"),
			&WorldStoreNative::rail_height);

	ClassDB::bind_method(D_METHOD("set_belt_ends_enabled", "enabled"), &WorldStoreNative::set_belt_ends_enabled);
	ClassDB::bind_method(D_METHOD("compute_joins", "dirty_chunks"), &WorldStoreNative::compute_joins, DEFVAL(Variant()));
	ClassDB::bind_method(D_METHOD("compute_joins_packed", "dirty_chunks"), &WorldStoreNative::compute_joins_packed, DEFVAL(Variant()));
	ClassDB::bind_method(D_METHOD("take_dirty_cargo_chunks"), &WorldStoreNative::take_dirty_cargo_chunks);
	ClassDB::bind_method(D_METHOD("compute_cargo_mask", "x0", "y0", "x1", "y1", "ghosts"),
			&WorldStoreNative::compute_cargo_mask, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("unlink_pipes_around", "tile_x", "tile_y"), &WorldStoreNative::unlink_pipes_around);

	ClassDB::bind_method(D_METHOD("sub_ring_diff", "old_center", "old_radius", "new_center", "new_radius"),
			&WorldStoreNative::sub_ring_diff);
	ClassDB::bind_method(D_METHOD("sub_shift_rows", "old_center", "new_center", "radius", "sub_rows"),
			&WorldStoreNative::sub_shift_rows);
	ClassDB::bind_method(D_METHOD("sub_prio_order", "radius", "sector", "lead", "walk_mode"), &WorldStoreNative::sub_prio_order, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("sub_square_rows", "center", "radius", "row_grid"), &WorldStoreNative::sub_square_rows);
	ClassDB::bind_method(D_METHOD("lod_band_sweep", "center", "lo", "hi", "start_ring", "start_pos", "max_cells", "min_cx", "max_cx", "min_cy", "max_cy"),
			&WorldStoreNative::lod_band_sweep, DEFVAL(-0x3fffffff), DEFVAL(0x3fffffff), DEFVAL(-0x3fffffff), DEFVAL(0x3fffffff));
	ClassDB::bind_method(D_METHOD("lod_bands_due", "band_state", "at", "p", "ortho", "gen", "now_msec", "high", "reach"),
			&WorldStoreNative::lod_bands_due);
}

} // namespace godot
