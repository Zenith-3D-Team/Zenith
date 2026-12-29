// SPDX-License-Identifier: GPL-3.0-or-later
#include "building_joins_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>

using namespace godot;

namespace {
constexpr int32_t CHUNK = 32;

int32_t floor_div(int32_t a, int32_t b) {
	const int32_t q = a / b;
	return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q;
}

uint64_t chunk_key(int32_t cx, int32_t cy) {
	return ((uint64_t)(uint32_t)cx << 32) | (uint64_t)(uint32_t)cy;
}

void drop_id(std::unordered_map<uint64_t, std::vector<int64_t>> &map, uint64_t key, int64_t id) {
	auto it = map.find(key);
	if (it == map.end()) {
		return;
	}
	std::vector<int64_t> &ids = it->second;
	ids.erase(std::remove(ids.begin(), ids.end(), id), ids.end());
	if (ids.empty()) {
		map.erase(it);
	}
}
} // namespace

void BuildingJoinsNative::clear() {
	heat_.clear();
	heat_ports_.clear();
	heat_dirty_.clear();
	rails_.clear();
	rail_ends_.clear();
	rail_dirty_.clear();
	rail_waiting_.clear();
}

// --- heat ---------------------------------------------------------------------------------------

// A tile and one of its four neighbours: exact for coordinates within +-2^30 (Factorio's map ends at 10^6).
uint64_t BuildingJoinsNative::heat_key(int32_t ox, int32_t oy, int32_t nx, int32_t ny) {
	const int32_t dx = nx - ox, dy = ny - oy;
	const uint64_t side = dy < 0 ? 0 : (dx > 0 ? 1 : (dy > 0 ? 2 : 3));
	return ((uint64_t)(uint32_t)(ox + (1 << 30)) << 33) | ((uint64_t)(uint32_t)(oy + (1 << 30)) << 2) | side;
}

void BuildingJoinsNative::set_heat_shape(int64_t p_proto, const PackedFloat32Array &p_xyway) {
	HeatShape s;
	for (int64_t i = 0; i + 2 < p_xyway.size() && s.way.size() < 16; i += 3) {
		s.xy.push_back(p_xyway[i]);
		s.xy.push_back(p_xyway[i + 1]);
		s.way.push_back((int32_t)p_xyway[i + 2]);
	}
	heat_shapes_[p_proto] = s;
}

void BuildingJoinsNative::clear_heat() {
	heat_shapes_.clear();
	heat_.clear();
	heat_ports_.clear();
	heat_dirty_.clear();
}

void BuildingJoinsNative::touch_heat(const HeatPort &p) {
	auto it = heat_ports_.find(heat_key(p.nx, p.ny, p.ox, p.oy));
	if (it != heat_ports_.end()) {
		heat_dirty_.insert(it->second.begin(), it->second.end());
	}
}

void BuildingJoinsNative::add_heat(int64_t p_id, int64_t p_proto, int p_dir, bool p_mirrored, const Vector2 &p_pos) {
	remove_heat(p_id);
	auto shape = heat_shapes_.find(p_proto);
	if (shape == heat_shapes_.end()) {
		return;
	}
	static const int32_t step_x[4] = { 0, 1, 0, -1 };
	static const int32_t step_y[4] = { -1, 0, 1, 0 };
	Heat h;
	const HeatShape &s = shape->second;
	const int turns = ((p_dir + 2) >> 2) & 3;
	for (size_t i = 0; i < s.way.size(); i++) {
		double x = s.xy[i * 2], y = s.xy[i * 2 + 1];
		int way = (s.way[i] >> 2) & 3;
		if (p_mirrored) {
			x = -x;
			way = (4 - way) & 3;
		}
		for (int t = 0; t < turns; t++) { // a quarter turn clockwise, y south
			const double was = x;
			x = -y;
			y = was;
		}
		way = (way + turns) & 3;
		HeatPort p;
		p.ox = (int32_t)std::floor(p_pos.x + x);
		p.oy = (int32_t)std::floor(p_pos.y + y);
		p.nx = p.ox + step_x[way];
		p.ny = p.oy + step_y[way];
		p.bit = (int32_t)i;
		h.ports.push_back(p);
	}
	for (const HeatPort &p : h.ports) {
		heat_ports_[heat_key(p.ox, p.oy, p.nx, p.ny)].push_back(p_id);
		touch_heat(p);
	}
	heat_[p_id] = h;
	heat_dirty_.insert(p_id);
}

bool BuildingJoinsNative::remove_heat(int64_t p_id) {
	auto it = heat_.find(p_id);
	if (it == heat_.end()) {
		return false;
	}
	for (const HeatPort &p : it->second.ports) {
		drop_id(heat_ports_, heat_key(p.ox, p.oy, p.nx, p.ny), p_id);
		touch_heat(p);
	}
	heat_.erase(it);
	heat_dirty_.erase(p_id);
	return true;
}

bool BuildingJoinsNative::heat_leads(const Vector2i &p_own, const Vector2i &p_next) const {
	return heat_ports_.count(heat_key(p_own.x, p_own.y, p_next.x, p_next.y)) != 0;
}

PackedInt64Array BuildingJoinsNative::take_heat() {
	PackedInt64Array out;
	for (int64_t id : heat_dirty_) {
		auto it = heat_.find(id);
		if (it == heat_.end()) {
			continue;
		}
		Heat &h = it->second;
		int64_t mask = 0;
		for (const HeatPort &p : h.ports) {
			auto met = heat_ports_.find(heat_key(p.nx, p.ny, p.ox, p.oy));
			if (met == heat_ports_.end()) {
				continue;
			}
			for (int64_t other : met->second) {
				if (other != id) {
					mask |= int64_t(1) << p.bit;
					break;
				}
			}
		}
		if (mask != h.mask || !h.sent) {
			h.mask = mask;
			h.sent = true;
			out.push_back(id);
			out.push_back(mask);
		}
	}
	heat_dirty_.clear();
	return out;
}

// --- rails --------------------------------------------------------------------------------------

// Point (29 bits a coordinate), heading (4) and layer (1); `back`: the end that would meet it.
uint64_t BuildingJoinsNative::end_key(const RailEnd &e, bool back) {
	const uint64_t x = (uint64_t)(uint32_t)(e.x + (1 << 28)) & 0x1fffffff;
	const uint64_t y = (uint64_t)(uint32_t)(e.y + (1 << 28)) & 0x1fffffff;
	const uint64_t dir = (uint64_t)((back ? e.dir + 8 : e.dir) & 15);
	return (x << 34) | (y << 5) | (dir << 1) | (uint64_t)(e.layer & 1);
}

void BuildingJoinsNative::set_rail_shape(int p_kind, int p_dir, const PackedInt32Array &p_ends) {
	if (p_ends.size() != 8) {
		return;
	}
	std::vector<RailEnd> ends(2);
	for (int i = 0; i < 2; i++) {
		RailEnd &e = ends[i];
		e.x = p_ends[i * 4];
		e.y = p_ends[i * 4 + 1];
		e.dir = p_ends[i * 4 + 2] & 15;
		e.layer = p_ends[i * 4 + 3] & 1;
		std::vector<Lead> &l = leads_[((e.dir + 8) & 15) * 2 + e.layer];
		l.push_back({ -e.x, -e.y });
	}
	rail_shapes_[(int64_t)p_kind * 16 + (p_dir & 15)] = ends;
}

void BuildingJoinsNative::touch_rail(const RailEnd &e) {
	auto it = rail_ends_.find(end_key(e, true));
	if (it != rail_ends_.end()) {
		rail_dirty_.insert(it->second.begin(), it->second.end());
	}
}

void BuildingJoinsNative::add_rail(int64_t p_id, int p_kind, int p_dir, int p_x, int p_y) {
	remove_rail(p_id);
	auto shape = rail_shapes_.find((int64_t)p_kind * 16 + (p_dir & 15));
	if (shape == rail_shapes_.end()) {
		return;
	}
	Rail r;
	for (int i = 0; i < 2; i++) {
		r.ends[i] = shape->second[i];
		r.ends[i].x += p_x;
		r.ends[i].y += p_y;
		rail_ends_[end_key(r.ends[i], false)].push_back(p_id);
		touch_rail(r.ends[i]);
	}
	rails_[p_id] = r;
	rail_dirty_.insert(p_id);
}

bool BuildingJoinsNative::remove_rail(int64_t p_id) {
	auto it = rails_.find(p_id);
	if (it == rails_.end()) {
		return false;
	}
	for (const RailEnd &e : it->second.ends) {
		drop_id(rail_ends_, end_key(e, false), p_id);
		touch_rail(e);
	}
	rails_.erase(it);
	rail_dirty_.erase(p_id);
	rail_waiting_.erase(p_id);
	return true;
}

bool BuildingJoinsNative::joined(int64_t id, const RailEnd &e) const {
	auto it = rail_ends_.find(end_key(e, true));
	if (it == rail_ends_.end()) {
		return false;
	}
	for (int64_t other : it->second) {
		if (other != id) {
			return true;
		}
	}
	return false;
}

void BuildingJoinsNative::chunks_of(const RailEnd &e, std::unordered_set<uint64_t> &out) const {
	auto it = leads_.find((e.dir & 15) * 2 + (e.layer & 1));
	if (it == leads_.end()) {
		return;
	}
	for (const Lead &l : it->second) {
		out.insert(chunk_key(floor_div(e.x + l.x, CHUNK), floor_div(e.y + l.y, CHUNK)));
	}
}

PackedInt32Array BuildingJoinsNative::ask_chunks() const {
	std::unordered_set<uint64_t> need;
	for (const std::unordered_set<int64_t> *set : { &rail_dirty_, &rail_waiting_ }) {
		for (int64_t id : *set) {
			auto it = rails_.find(id);
			if (it == rails_.end()) {
				continue;
			}
			for (const RailEnd &e : it->second.ends) {
				if (!joined(id, e)) {
					chunks_of(e, need);
				}
			}
		}
	}
	PackedInt32Array out;
	for (uint64_t k : need) {
		out.push_back((int32_t)(uint32_t)(k >> 32));
		out.push_back((int32_t)(uint32_t)k);
	}
	return out;
}

PackedInt64Array BuildingJoinsNative::settle_rails(const PackedInt32Array &p_chunks, const PackedByteArray &p_ready) {
	std::unordered_set<uint64_t> ready;
	for (int64_t i = 0; i < p_ready.size() && i * 2 + 1 < p_chunks.size(); i++) {
		if (p_ready[i] != 0) {
			ready.insert(chunk_key(p_chunks[i * 2], p_chunks[i * 2 + 1]));
		}
	}
	std::unordered_set<int64_t> look = rail_dirty_;
	look.insert(rail_waiting_.begin(), rail_waiting_.end());
	rail_dirty_.clear();
	rail_waiting_.clear();
	PackedInt64Array out;
	std::unordered_set<uint64_t> need;
	for (int64_t id : look) {
		auto it = rails_.find(id);
		if (it == rails_.end()) {
			continue;
		}
		Rail &r = it->second;
		int32_t open = 0;
		for (int i = 0; i < 2; i++) {
			if (joined(id, r.ends[i])) {
				continue;
			}
			need.clear();
			chunks_of(r.ends[i], need);
			bool all = true;
			for (uint64_t k : need) {
				all = all && ready.count(k) != 0;
			}
			if (all) {
				open |= 1 << i;
			} else {
				open |= r.open & (1 << i); // not known now: as it was
				rail_waiting_.insert(id);
			}
		}
		if (open != r.open) {
			r.open = open;
			out.push_back(id);
			out.push_back(open);
		}
	}
	return out;
}

void BuildingJoinsNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("clear"), &BuildingJoinsNative::clear);
	ClassDB::bind_method(D_METHOD("set_heat_shape", "proto", "xyway"), &BuildingJoinsNative::set_heat_shape);
	ClassDB::bind_method(D_METHOD("clear_heat"), &BuildingJoinsNative::clear_heat);
	ClassDB::bind_method(D_METHOD("has_heat_shape", "proto"), &BuildingJoinsNative::has_heat_shape);
	ClassDB::bind_method(D_METHOD("add_heat", "id", "proto", "dir", "mirrored", "pos"), &BuildingJoinsNative::add_heat);
	ClassDB::bind_method(D_METHOD("remove_heat", "id"), &BuildingJoinsNative::remove_heat);
	ClassDB::bind_method(D_METHOD("heat_leads", "own", "next"), &BuildingJoinsNative::heat_leads);
	ClassDB::bind_method(D_METHOD("take_heat"), &BuildingJoinsNative::take_heat);
	ClassDB::bind_method(D_METHOD("set_rail_shape", "kind", "dir", "ends"), &BuildingJoinsNative::set_rail_shape);
	ClassDB::bind_method(D_METHOD("add_rail", "id", "kind", "dir", "x", "y"), &BuildingJoinsNative::add_rail);
	ClassDB::bind_method(D_METHOD("remove_rail", "id"), &BuildingJoinsNative::remove_rail);
	ClassDB::bind_method(D_METHOD("rails_pending"), &BuildingJoinsNative::rails_pending);
	ClassDB::bind_method(D_METHOD("rails_waiting"), &BuildingJoinsNative::rails_waiting);
	ClassDB::bind_method(D_METHOD("ask_chunks"), &BuildingJoinsNative::ask_chunks);
	ClassDB::bind_method(D_METHOD("settle_rails", "chunks", "ready"), &BuildingJoinsNative::settle_rails);
	ClassDB::bind_method(D_METHOD("rail_count"), &BuildingJoinsNative::rail_count);
}
