// BeltLaneRouterNative: belt v2's lane table, links and router in C++ (see the header). GPL-3.0 like the rest of Zenith.

#include "belt_lane_router_native.h"
#include "lines_v2.h"
#include "wire_count.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>

#include <godot_cpp/core/class_db.hpp>

namespace godot {

namespace {

constexpr int64_t CURVE = 2;
constexpr int64_t UG_VISIBLE = 3;
constexpr int64_t UG_HIDDEN = 4;
constexpr int64_t SPLIT_IN = 5;
constexpr int64_t SPLIT_OUT = 6;
constexpr int64_t LOADER = 7;
constexpr int64_t OTHER = 8;
constexpr int64_t END_DEAD = 0;
constexpr int64_t END_SINK = 1;
constexpr int64_t END_SPLIT = 4;
constexpr int64_t END_SIDE = 5;
constexpr int64_t SHAPE_STRAIGHT = 0;
constexpr int64_t SHAPE_CURVE = 1;
constexpr int64_t SHAPE_HIDDEN = 2;
constexpr int64_t SHAPE_SPLITTER = 3;
constexpr int64_t SHAPE_LOADER = 4;
constexpr int64_t SHAPE_OTHER = 5;
constexpr int64_t MODE_RULE = 0;
constexpr int64_t MODE_UNSURE = 1;
constexpr int64_t MODE_OBSERVED = 2;
constexpr int64_t MODE_UG_IN = 3;
constexpr int64_t MODE_UG_OUT = 4;

// The numbers of a wire list (PackedInt64Array or Array), false when it is neither.
bool lr_list(const Variant &v, std::vector<int64_t> &out) {
	out.clear();
	if (v.get_type() == Variant::PACKED_INT64_ARRAY) {
		const PackedInt64Array a = v;
		out.resize(size_t(a.size()));
		if (a.size() > 0) {
			std::memcpy(out.data(), a.ptr(), size_t(a.size()) * sizeof(int64_t));
		}
		return true;
	}
	if (v.get_type() == Variant::ARRAY) {
		// (one conversion inside the engine: element by element through the extension interface cost ~50 ns each)
		const PackedInt64Array a = PackedInt64Array(Array(v));
		out.resize(size_t(a.size()));
		if (a.size() > 0) {
			std::memcpy(out.data(), a.ptr(), size_t(a.size()) * sizeof(int64_t));
		}
		return true;
	}
	return false;
}

} // namespace

void LrGrid::add(int64_t c, int64_t key) {
	const uint32_t *p = idx.get(c);
	uint32_t slot;
	if (p != nullptr) {
		slot = *p;
	} else if (!free_slots.empty()) {
		slot = free_slots.back();
		free_slots.pop_back();
		idx.set(c, slot);
	} else {
		slot = uint32_t(cells.size());
		cells.emplace_back();
		idx.set(c, slot);
	}
	cells[slot].push_back(key);
}

void LrGrid::del(int64_t c, int64_t key) {
	const uint32_t *p = idx.get(c);
	if (p == nullptr) {
		return;
	}
	const uint32_t slot = *p;
	std::vector<int64_t> &a = cells[slot];
	for (size_t i = 0; i < a.size(); ++i) {
		if (a[i] == key) {
			a.erase(a.begin() + std::ptrdiff_t(i));
			break;
		}
	}
	if (a.empty()) {
		idx.erase(c);
		free_slots.push_back(slot);
	}
}

namespace {

void vec_erase_first(std::vector<int64_t> &a, int64_t k) {
	for (size_t i = 0; i < a.size(); ++i) {
		if (a[i] == k) {
			a.erase(a.begin() + std::ptrdiff_t(i));
			return;
		}
	}
}

PackedInt64Array lr_pack(const LrOrderedSet &s) {
	PackedInt64Array out;
	out.resize(int64_t(s.size()));
	int64_t *w = out.ptrw();
	for (int64_t k : s.v) {
		if (k != LrOrderedSet::TOMB) {
			*w++ = k;
		}
	}
	return out;
}

PackedInt64Array lr_packed(const std::vector<int64_t> &v) {
	PackedInt64Array out;
	out.resize(int64_t(v.size()));
	if (!v.empty()) {
		std::memcpy(out.ptrw(), v.data(), v.size() * sizeof(int64_t));
	}
	return out;
}

Dictionary lr_dict(const LrOrderedSet &s) {
	Dictionary out;
	for (int64_t k : s.v) {
		if (k != LrOrderedSet::TOMB) {
			out[k] = true;
		}
	}
	return out;
}

} // namespace

bool LrOrderedSet::add(int64_t k) {
	if (at.has(k)) {
		return false;
	}
	at.set(k, uint32_t(v.size()));
	v.push_back(k);
	return true;
}

bool LrOrderedSet::erase(int64_t k) {
	const uint32_t *p = at.get(k);
	if (p == nullptr) {
		return false;
	}
	v[*p] = TOMB;
	at.erase(k);
	if (v.size() > 64 && at.size() * 2 < v.size()) {
		compact();
	}
	return true;
}

void LrOrderedSet::compact() {
	size_t n = 0;
	for (size_t i = 0; i < v.size(); ++i) {
		if (v[i] != TOMB) {
			v[n] = v[i];
			at.set(v[n], uint32_t(n));
			++n;
		}
	}
	v.resize(n);
}

void BeltLaneRouterNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("update", "parts", "jn", "walk_fix"), &BeltLaneRouterNative::update);
	ClassDB::bind_method(D_METHOD("route_update", "parts", "jn", "walk_fix"), &BeltLaneRouterNative::route_update);
	ClassDB::bind_method(D_METHOD("update_summary"), &BeltLaneRouterNative::update_summary);
	ClassDB::bind_method(D_METHOD("prep_step", "parts", "budget_us", "jn", "walk_fix"), &BeltLaneRouterNative::prep_step);
	ClassDB::bind_method(D_METHOD("prep_reset"), &BeltLaneRouterNative::prep_reset);
	ClassDB::bind_method(D_METHOD("prep_active"), &BeltLaneRouterNative::prep_active);
	ClassDB::bind_method(D_METHOD("needs_idle", "parts"), &BeltLaneRouterNative::needs_idle);
	ClassDB::bind_method(D_METHOD("has_v2", "key"), &BeltLaneRouterNative::has_v2);
	ClassDB::bind_method(D_METHOD("v2_count"), &BeltLaneRouterNative::v2_count);
	ClassDB::bind_method(D_METHOD("v2_keys"), &BeltLaneRouterNative::v2_keys);
	ClassDB::bind_method(D_METHOD("has_v1", "key"), &BeltLaneRouterNative::has_v1);
	ClassDB::bind_method(D_METHOD("v1_count"), &BeltLaneRouterNative::v1_count);
	ClassDB::bind_method(D_METHOD("v1_keys"), &BeltLaneRouterNative::v1_keys);
	ClassDB::bind_method(D_METHOD("has_lane", "key"), &BeltLaneRouterNative::has_lane);
	ClassDB::bind_method(D_METHOD("lane_rec", "key"), &BeltLaneRouterNative::lane_rec);
	ClassDB::bind_method(D_METHOD("lane_keys"), &BeltLaneRouterNative::lane_keys);
	ClassDB::bind_method(D_METHOD("has_circuit", "unit"), &BeltLaneRouterNative::has_circuit);
	ClassDB::bind_method(D_METHOD("unit_stopped", "unit"), &BeltLaneRouterNative::unit_stopped);
	ClassDB::bind_method(D_METHOD("stop_ops"), &BeltLaneRouterNative::stop_ops);
	ClassDB::bind_method(D_METHOD("set_stopped_v2", "v"), &BeltLaneRouterNative::set_stopped_v2);
	ClassDB::bind_method(D_METHOD("set_lane_splitter_v2", "v"), &BeltLaneRouterNative::set_lane_splitter_v2);
	ClassDB::bind_method(D_METHOD("set_ug_join", "v"), &BeltLaneRouterNative::set_ug_join);
	ClassDB::bind_method(D_METHOD("set_linked_belt_v2", "v"), &BeltLaneRouterNative::set_linked_belt_v2);
	ClassDB::bind_method(D_METHOD("has_unread", "key"), &BeltLaneRouterNative::has_unread);
	ClassDB::bind_method(D_METHOD("unread_count"), &BeltLaneRouterNative::unread_count);
	ClassDB::bind_method(D_METHOD("mark_unread", "key"), &BeltLaneRouterNative::mark_unread);
	ClassDB::bind_method(D_METHOD("clear_unread", "key"), &BeltLaneRouterNative::clear_unread);
	ClassDB::bind_method(D_METHOD("has_jside", "sk"), &BeltLaneRouterNative::has_jside);
	ClassDB::bind_method(D_METHOD("jside_count"), &BeltLaneRouterNative::jside_count);
	ClassDB::bind_method(D_METHOD("jdirty"), &BeltLaneRouterNative::jdirty);
	ClassDB::bind_method(D_METHOD("pc_ok"), &BeltLaneRouterNative::pc_ok);
	ClassDB::bind_method(D_METHOD("set_pc_ok", "v"), &BeltLaneRouterNative::set_pc_ok);
	ClassDB::bind_method(D_METHOD("last_topo"), &BeltLaneRouterNative::last_topo);
	ClassDB::bind_method(D_METHOD("has_changed", "key"), &BeltLaneRouterNative::has_changed);
	ClassDB::bind_method(D_METHOD("has_dropped_v2", "key"), &BeltLaneRouterNative::has_dropped_v2);
	ClassDB::bind_method(D_METHOD("has_demoted", "key"), &BeltLaneRouterNative::has_demoted);
	ClassDB::bind_method(D_METHOD("demoted_count"), &BeltLaneRouterNative::demoted_count);
	ClassDB::bind_method(D_METHOD("v2_changed"), &BeltLaneRouterNative::v2_changed);
	ClassDB::bind_method(D_METHOD("changed_keys"), &BeltLaneRouterNative::changed_keys);
	ClassDB::bind_method(D_METHOD("dropped_v2_keys"), &BeltLaneRouterNative::dropped_v2_keys);
	ClassDB::bind_method(D_METHOD("demoted_keys"), &BeltLaneRouterNative::demoted_keys);
	ClassDB::bind_method(D_METHOD("v2_new_keys"), &BeltLaneRouterNative::v2_new_keys);
	ClassDB::bind_method(D_METHOD("last_stats"), &BeltLaneRouterNative::last_stats);
	ClassDB::bind_method(D_METHOD("last_patch_keys"), &BeltLaneRouterNative::last_patch_keys);
	ClassDB::bind_method(D_METHOD("build_rebuild_pieces", "jn"), &BeltLaneRouterNative::build_rebuild_pieces);
	ClassDB::bind_method(D_METHOD("build_patch_pieces", "jn", "patch_mode", "include_gone"), &BeltLaneRouterNative::build_patch_pieces);
	ClassDB::bind_method(D_METHOD("build_junctions", "jn", "outprio_observed"), &BeltLaneRouterNative::build_junctions);
	ClassDB::bind_method(D_METHOD("clear_pc_dirty"), &BeltLaneRouterNative::clear_pc_dirty);
	ClassDB::bind_method(D_METHOD("sync_line_cache"), &BeltLaneRouterNative::sync_line_cache);
	ClassDB::bind_method(D_METHOD("lc_size"), &BeltLaneRouterNative::lc_size);
	ClassDB::bind_method(D_METHOD("lc_dirty_empty"), &BeltLaneRouterNative::lc_dirty_empty);
	ClassDB::bind_method(D_METHOD("set_lc_full"), &BeltLaneRouterNative::set_lc_full);
	ClassDB::bind_method(D_METHOD("drop_point", "x", "y"), &BeltLaneRouterNative::drop_point);
	ClassDB::bind_method(D_METHOD("lane_point", "key", "pos"), &BeltLaneRouterNative::lane_point);
	ClassDB::bind_method(D_METHOD("split_units"), &BeltLaneRouterNative::split_units);
	ClassDB::bind_method(D_METHOD("unit_lanes", "unit"), &BeltLaneRouterNative::unit_lanes);
	ClassDB::bind_method(D_METHOD("sides"), &BeltLaneRouterNative::sides);
	ClassDB::bind_method(D_METHOD("link_of", "key"), &BeltLaneRouterNative::link_of);
	ClassDB::bind_method(D_METHOD("junction_touch", "key"), &BeltLaneRouterNative::junction_touch);
	ClassDB::bind_method(D_METHOD("lane_count"), &BeltLaneRouterNative::lane_count);
}

// GDScript's floori(float(a) / float(b)) for the positions the wire sends (well inside a double's exact range).
int64_t BeltLaneRouterNative::fdiv(int64_t a, int64_t b) {
	return int64_t(std::floor(double(a) / double(b)));
}

void BeltLaneRouterNative::grid_add(LrGrid &g, int64_t c, int64_t key) {
	g.add(c, key);
}

void BeltLaneRouterNative::grid_del(LrGrid &g, int64_t c, int64_t key) {
	g.del(c, key);
}

bool BeltLaneRouterNative::side_target_kind(const Rec &r) {
	return (r[2] == 256 && r[1] <= CURVE) || r[1] == UG_VISIBLE;
}

const BeltLaneRouterNative::Rec *BeltLaneRouterNative::rec_of(int64_t key) const {
	return lanes_.get(key);
}

void BeltLaneRouterNative::pc(int64_t key) {
	pc_dirty_.add(key);
	if (pc_seen_.set(key, 1)) {
		pc_.push_back(key);
	}
}

void BeltLaneRouterNative::lc(int64_t key) {
	lc_dirty_.add(key);
	if (lc_seen_.set(key, 1)) {
		lc_.push_back(key);
	}
}

void BeltLaneRouterNative::v2_set(int64_t key) {
	on_v2_.add(key);
	v2_ops_.push_back(key);
	v2_ops_.push_back(1);
}

bool BeltLaneRouterNative::v2_erase(int64_t key) {
	if (!on_v2_.erase(key)) {
		return false;
	}
	unread_.erase(key);
	v2_ops_.push_back(key);
	v2_ops_.push_back(0);
	return true;
}

void BeltLaneRouterNative::v1_set(int64_t key) {
	on_v1_.add(key);
	v1_ops_.push_back(key);
	v1_ops_.push_back(1);
}

void BeltLaneRouterNative::v1_erase(int64_t key) {
	if (on_v1_.erase(key)) {
		v1_ops_.push_back(key);
		v1_ops_.push_back(0);
	}
}

// belt_v2_adapter.gd _lane_add
void BeltLaneRouterNative::lane_add(int64_t key, const Rec &rec) {
	if (lanes_.has(key)) {
		lane_remove(key, false);
	}
	lanes_.set(key, rec);
	lane_keys_.add(key);
	lane_ops_.push_back(key);
	lane_ops_.push_back(1);
	for (int j = 0; j < 12; ++j) {
		lane_recs_.push_back(rec[size_t(j)]);
	}
	pc(key);
	lc(key);
	grid_add(entry_grid_, cell(fdiv(rec[8], 32), fdiv(rec[9], 32)), key);
	grid_add(exit_grid_, cell(fdiv(rec[4], 32), fdiv(rec[5], 32)), key);
	grid_add(exit_wide_, cell(fdiv(rec[4], 512), fdiv(rec[5], 512)), key);
	if (side_target_kind(rec)) {
		grid_add(target_grid_, cell(fdiv(rec[4], 512), fdiv(rec[5], 512)), key);
	}
	const int64_t unit = (key - 1) / 8;
	unit_lanes_[unit].push_back(key);
	if (rec[1] == SPLIT_IN) {
		split_units_.add(unit);
	}
	if (split_units_.has(unit)) {
		jdirty_ = true;
	}
	if (rec[11] > 0) {
		explicit_waiters_[rec[11]].push_back(key);
	}
	auto ew = explicit_waiters_.find(key);
	if (ew != explicit_waiters_.end()) {
		for (int64_t wk : ew->second) {
			if (wk != key && lanes_.has(wk)) {
				relink_.add(wk);
			}
		}
	}
	mark_near(rec);
	relink_.add(key);
	seeds_.add(key);
}

// belt_v2_adapter.gd _lane_remove
void BeltLaneRouterNative::lane_remove(int64_t key, bool forget) {
	lc(key);
	const Rec rec = lanes_.at(key);
	if (rec[11] > 0) {
		auto ew = explicit_waiters_.find(rec[11]);
		if (ew != explicit_waiters_.end()) {
			vec_erase_first(ew->second, key);
			if (ew->second.empty()) {
				explicit_waiters_.erase(ew);
			}
		}
	}
	grid_del(entry_grid_, cell(fdiv(rec[8], 32), fdiv(rec[9], 32)), key);
	grid_del(exit_grid_, cell(fdiv(rec[4], 32), fdiv(rec[5], 32)), key);
	grid_del(exit_wide_, cell(fdiv(rec[4], 512), fdiv(rec[5], 512)), key);
	grid_del(target_grid_, cell(fdiv(rec[4], 512), fdiv(rec[5], 512)), key);
	const int64_t unit = (key - 1) / 8;
	auto ul = unit_lanes_.find(unit);
	if (ul != unit_lanes_.end()) {
		vec_erase_first(ul->second, key);
	}
	if (split_units_.has(unit)) {
		jdirty_ = true;
	}
	if (ul == unit_lanes_.end() || ul->second.empty()) {
		if (ul != unit_lanes_.end()) {
			unit_lanes_.erase(ul);
		}
		split_units_.erase(unit);
		stopped_.erase(unit);
	}
	auto pv = prevs_.find(key);
	if (pv != prevs_.end()) {
		const std::vector<int64_t> copy = pv->second;
		for (int64_t p : copy) {
			relink_.add(p);
		}
	}
	auto si = side_in_.find(key);
	if (si != side_in_.end()) {
		const std::vector<int64_t> copy = si->second;
		for (int64_t q : copy) {
			relink_.add(q);
		}
	}
	set_next(key, -1);
	set_side(key, -1);
	out_.erase(key);
	mark_near(rec);
	if (forget) {
		lanes_.erase(key);
		lane_keys_.erase(key);
		lane_ops_.push_back(key);
		lane_ops_.push_back(0);
		relink_.erase(key);
		seeds_.erase(key);
		auto ul2 = unit_lanes_.find(unit);
		if (ul2 != unit_lanes_.end()) {
			for (int64_t u : ul2->second) {
				seeds_.add(u);
			}
		}
	}
}

void BeltLaneRouterNative::mark_near(const Rec &rec) {
	const int64_t cx = fdiv(rec[8], 32), cy = fdiv(rec[9], 32);
	for (int dx = -1; dx <= 1; ++dx) {
		for (int dy = -1; dy <= 1; ++dy) {
			const std::vector<int64_t> *it = exit_grid_.find(cell(cx + dx, cy + dy));
			if (it != nullptr) {
				for (int64_t k : *it) {
					relink_.add(k);
					++dbg_near_;
				}
			}
		}
	}
	const int64_t sx = fdiv(rec[4], 512), sy = fdiv(rec[5], 512);
	for (int dx = -1; dx <= 1; ++dx) {
		for (int dy = -1; dy <= 1; ++dy) {
			const std::vector<int64_t> *it = exit_wide_.find(cell(sx + dx, sy + dy));
			if (it != nullptr) {
				for (int64_t k : *it) {
					relink_.add(k);
					++dbg_wide_;
				}
			}
		}
	}
	auto ul = unit_lanes_.find((rec[0] - 1) / 8);
	if (ul != unit_lanes_.end()) {
		for (int64_t k : ul->second) {
			seeds_.add(k);
		}
	}
}

// belt_v2_adapter.gd _link
void BeltLaneRouterNative::link(int64_t key) {
	pc(key);
	const Rec &r = lanes_.at(key);
	const int64_t kind = r[1];
	const int64_t bn = r[11];
	if (kind == OTHER) {
		if (ug_back_half(key) || !linked_belt_v2_) {
			set_next(key, -1);
			set_side(key, -1);
			out_.erase(key);
			return;
		}
		if (r[10] == 1) {
			if (bn < 0) {
				out_.set(key, 1);
				set_next(key, -1);
				set_side(key, -1);
			} else {
				out_.erase(key);
				set_next(key, bn > 0 && lanes_.has(bn) ? bn : -1);
				set_side(key, -1);
			}
			return;
		}
	}
	if (bn < 0) {
		const int64_t st_key = (kind != SPLIT_IN && kind != UG_HIDDEN) ? side_target(key) : -1;
		if (st_key >= 0 && lanes_.has(st_key)) {
			out_.erase(key);
			set_next(key, -1);
			set_side(key, st_key);
			return;
		}
		out_.set(key, 1);
		set_next(key, -1);
		set_side(key, -1);
		return;
	}
	out_.erase(key);
	int64_t nxt = -1;
	if (bn > 0) {
		nxt = lanes_.has(bn) ? bn : -1;
	} else if (kind != SPLIT_IN) {
		nxt = geo_next(key);
	}
	set_next(key, nxt);
	if (nxt >= 0 || kind == SPLIT_IN || kind == UG_HIDDEN) {
		set_side(key, -1);
		return;
	}
	set_side(key, side_target(key));
}

void BeltLaneRouterNative::set_next(int64_t key, int64_t nxt) {
	auto it = next_.find(key);
	const int64_t old = it == next_.end() ? -1 : it->second;
	if (old == nxt) {
		next_[key] = nxt;
		return;
	}
	if (old >= 0) {
		auto pv = prevs_.find(old);
		if (pv != prevs_.end()) {
			vec_erase_first(pv->second, key);
			if (pv->second.empty()) {
				prevs_.erase(pv);
			}
		}
	}
	next_[key] = nxt;
	if (nxt >= 0) {
		prevs_[nxt].push_back(key);
	}
}

void BeltLaneRouterNative::set_side(int64_t key, int64_t tgt) {
	auto it = side_.find(key);
	const int64_t old = it == side_.end() ? -1 : it->second;
	if (old == tgt) {
		return;
	}
	jdirty_ = true;
	if (old >= 0) {
		auto si = side_in_.find(old);
		if (si != side_in_.end()) {
			vec_erase_first(si->second, key);
			if (si->second.empty()) {
				side_in_.erase(si);
			}
		}
		seeds_.add(old);
	}
	if (tgt < 0) {
		side_.erase(key);
		side_keys_.erase(key);
		return;
	}
	side_[key] = tgt;
	side_keys_.add(key);
	side_in_[tgt].push_back(key);
	seeds_.add(tgt);
}

int64_t BeltLaneRouterNative::geo_next(int64_t key) const {
	const Rec &a = lanes_.at(key);
	const int64_t kind = a[1];
	const int64_t cx = fdiv(a[4], 32), cy = fdiv(a[5], 32);
	int64_t nxt = -1;
	for (int dx = -1; dx <= 1; ++dx) {
		for (int dy = -1; dy <= 1; ++dy) {
			const std::vector<int64_t> *it = entry_grid_.find(cell(cx + dx, cy + dy));
			if (it == nullptr) {
				continue;
			}
			for (int64_t b : *it) {
				if (b == key) {
					continue;
				}
				const Rec &r = lanes_.at(b);
				if (r[1] == UG_HIDDEN || ug_back_half(b)) {
					continue;
				}
				if (std::llabs(a[4] - r[8]) > 4 || std::llabs(a[5] - r[9]) > 4) {
					continue;
				}
				if (kind == UG_HIDDEN && (r[1] != UG_VISIBLE || (b - 1) / 8 == (key - 1) / 8)) {
					continue;
				}
				nxt = b;
			}
		}
	}
	return nxt;
}

int64_t BeltLaneRouterNative::side_target(int64_t key) const {
	const Rec &a = lanes_.at(key);
	const int64_t unit = (key - 1) / 8;
	const int64_t sx = fdiv(a[4], 512), sy = fdiv(a[5], 512);
	int64_t best = -1;
	double best_d = 0.0;
	for (int dx = -1; dx <= 1; ++dx) {
		for (int dy = -1; dy <= 1; ++dy) {
			const std::vector<int64_t> *it = target_grid_.find(cell(sx + dx, sy + dy));
			if (it == nullptr) {
				continue;
			}
			for (int64_t b : *it) {
				if ((b - 1) / 8 == unit) {
					continue;
				}
				const Rec &r = lanes_.at(b);
				const double vx = double(r[4] - r[8]);
				const double vy = double(r[5] - r[9]);
				const double n2 = vx * vx + vy * vy;
				if (n2 == 0.0) {
					continue;
				}
				const double u = (double(a[4] - r[8]) * vx + double(a[5] - r[9]) * vy) / n2;
				if (!(0.05 < u && u < 0.95)) {
					continue;
				}
				// (GDScript's Vector2 is float: its length in float, as there)
				const float px = float(double(a[4]) - (double(r[8]) + vx * u));
				const float py = float(double(a[5]) - (double(r[9]) + vy * u));
				const double d = double(std::sqrt(px * px + py * py));
				if (d < 140.0 && (best < 0 || d < best_d)) {
					best = b;
					best_d = d;
				}
			}
		}
	}
	return best;
}

bool BeltLaneRouterNative::ug_back_half(int64_t key) const {
	const Rec *r = rec_of(key);
	if (r == nullptr || (*r)[1] != OTHER) {
		return false;
	}
	const Rec *v = rec_of(((key - 1) / 8) * 8 + 1);
	return v != nullptr && (*v)[1] == UG_VISIBLE;
}

bool BeltLaneRouterNative::lane_splitter(int64_t unit) const {
	const Rec *l3 = rec_of(unit * 8 + 3);
	return l3 != nullptr && (*l3)[1] == SPLIT_OUT;
}

bool BeltLaneRouterNative::bad(int64_t key) const {
	const Rec &r = lanes_.at(key);
	const int64_t kind = r[1];
	const int64_t unit = (key - 1) / 8;
	if (jn_) {
		if (kind == SPLIT_IN || kind == SPLIT_OUT) {
			return !lane_splitter_v2_ && lane_splitter(unit);
		}
		if (kind == OTHER && !ug_back_half(key)) {
			return !linked_belt_v2_;
		}
		return !stopped_v2_ && circuit_.has(unit);
	}
	if (kind == SPLIT_IN || kind == SPLIT_OUT || (kind == OTHER && !ug_back_half(key))) {
		return true;
	}
	if ((!stopped_v2_ && circuit_.has(unit)) || side_.count(key)) {
		return true;
	}
	return side_in_.count(key) > 0;
}

void BeltLaneRouterNative::neighbors(int64_t key, std::vector<int64_t> &out) const {
	out.clear();
	auto nx = next_.find(key);
	if (nx != next_.end() && nx->second >= 0) {
		out.push_back(nx->second);
	}
	auto pv = prevs_.find(key);
	if (pv != prevs_.end()) {
		out.insert(out.end(), pv->second.begin(), pv->second.end());
	}
	auto sd = side_.find(key);
	if (sd != side_.end()) {
		out.push_back(sd->second);
	}
	auto si = side_in_.find(key);
	if (si != side_in_.end()) {
		out.insert(out.end(), si->second.begin(), si->second.end());
	}
	auto ul = unit_lanes_.find((key - 1) / 8);
	if (ul != unit_lanes_.end()) {
		out.insert(out.end(), ul->second.begin(), ul->second.end());
	}
}

void BeltLaneRouterNative::pc_touch(int64_t key) {
	pc(key);
	auto pv = prevs_.find(key);
	if (pv != prevs_.end()) {
		for (int64_t p : pv->second) {
			pc(p);
		}
	}
}

bool BeltLaneRouterNative::route_fast(int64_t seed) {
	if (on_v1_.has(seed) || bad(seed)) {
		return false;
	}
	neighbors(seed, nbs2_);
	for (int64_t nb : nbs2_) {
		if (lanes_.has(nb) && (on_v1_.has(nb) || bad(nb))) {
			return false;
		}
	}
	if (!on_v2_.has(seed)) {
		v2_set(seed);
		lc(seed);
		v2_new_.add(seed);
		pc_touch(seed);
	}
	return true;
}

// belt_v2_adapter.gd _route_seed: visited 1 = walked, 2 = joined the fast way (with walk_fix a walk goes through those)
void BeltLaneRouterNative::route_seed(int64_t seed) {
	if (visited_.has(seed) || !lanes_.has(seed)) {
		return;
	}
	if (jn_ && route_fast(seed)) {
		visited_.set(seed, 2);
		return;
	}
	std::vector<int64_t> comp, stack{ seed };
	bool hit_v1 = false, is_bad = false;
	visited_.set(seed, 1);
	while (!stack.empty()) {
		const int64_t key = stack.back();
		stack.pop_back();
		if (on_v1_.has(key)) {
			hit_v1 = true;
			if (key != seed) {
				continue;
			}
		} else {
			comp.push_back(key);
		}
		if (bad(key)) {
			is_bad = true;
		}
		neighbors(key, nbs_);
		for (int64_t nb : nbs_) {
			const uint32_t *vit = visited_.get(nb);
			const bool seen = vit != nullptr && (*vit == 1 || !walk_fix_);
			if (!seen && lanes_.has(nb)) {
				visited_.set(nb, 1);
				stack.push_back(nb);
			}
		}
	}
	for (int64_t key : comp) {
		if (hit_v1 || is_bad) {
			if (v2_erase(key)) {
				lc(key);
				demoted_.add(key);
				pc_touch(key);
			}
			v1_set(key);
		} else if (!on_v2_.has(key)) {
			v2_set(key);
			lc(key);
			v2_new_.add(key);
			pc_touch(key);
		}
	}
}

void BeltLaneRouterNative::route() {
	const size_t n = relink_.v.size();
	for (size_t i = 0; i < n; ++i) {
		const int64_t key = relink_.v[i];
		if (key == LrOrderedSet::TOMB) {
			continue;
		}
		if (lanes_.has(key)) {
			link(key);
			++dbg_relinked_;
			seeds_.add(key);
		}
	}
	relink_.clear();
	visited_.clear();
	const size_t m = seeds_.v.size();
	for (size_t i = 0; i < m; ++i) {
		const int64_t seed = seeds_.v[i];
		if (seed != LrOrderedSet::TOMB) {
			route_seed(seed);
		}
	}
	seeds_.clear();
}

Dictionary BeltLaneRouterNative::update(const Array &parts, bool jn, bool walk_fix) {
	const bool topo = run_update_core(parts, jn, walk_fix, true);
	const auto t2 = std::chrono::steady_clock::now();
	Dictionary d;
	d["topo"] = topo;
	bool lane_sets_only = true;
	for (size_t i = 1; i < lane_ops_.size(); i += 2) {
		lane_sets_only = lane_sets_only && lane_ops_[i] == 1;
	}
	if (lane_sets_only) {
		Dictionary ls;
		for (size_t i = 0; i < lane_ops_.size(); i += 2) {
			PackedInt64Array rec;
			rec.resize(12);
			std::memcpy(rec.ptrw(), lane_recs_.data() + (i / 2) * 12, 12 * sizeof(int64_t));
			ls[lane_ops_[i]] = rec;
		}
		d["lanes_set"] = ls;
	}
	bool v2_sets_only = true;
	for (size_t i = 1; i < v2_ops_.size(); i += 2) {
		v2_sets_only = v2_sets_only && v2_ops_[i] == 1;
	}
	if (v2_sets_only) {
		Dictionary vs;
		for (size_t i = 0; i < v2_ops_.size(); i += 2) {
			vs[v2_ops_[i]] = true;
		}
		d["v2_set"] = vs;
	}
	Dictionary pcd, lcd;
	for (int64_t k : pc_) {
		pcd[k] = true;
	}
	for (int64_t k : lc_) {
		lcd[k] = true;
	}
	d["pc_d"] = pcd;
	d["lc_d"] = lcd;
	d["lane_ops"] = lr_packed(lane_ops_);
	d["lane_recs"] = lr_packed(lane_recs_);
	d["changed"] = lr_dict(changed_);
	d["dropped"] = lr_dict(dropped_);
	d["v2_ops"] = lr_packed(v2_ops_);
	d["v1_ops"] = lr_packed(v1_ops_);
	d["pc"] = lr_packed(pc_);
	d["lc"] = lr_packed(lc_);
	d["unread"] = lr_packed(unread_ops_);
	d["circuit_new"] = lr_packed(circuit_new_);
	d["jdirty"] = jdirty_;
	d["demoted"] = lr_dict(demoted_);
	d["v2_new"] = lr_dict(v2_new_);
	d["lanes_v2"] = int64_t(on_v2_.size());
	d["lanes_v1"] = int64_t(on_v1_.size());
	const auto t3 = std::chrono::steady_clock::now();
	using us = std::chrono::microseconds;
	d["us_table"] = last_us_[0];
	d["us_route"] = last_us_[1];
	d["n_near"] = last_us_[5];
	d["n_wide"] = last_us_[6];
	d["n_relinked"] = last_us_[7];
	d["us_pack"] = int64_t(std::chrono::duration_cast<us>(t3 - t2).count());
	return d;
}

bool BeltLaneRouterNative::route_update(const Array &parts, bool jn, bool walk_fix) {
	return run_update_core(parts, jn, walk_fix, false);
}

Dictionary BeltLaneRouterNative::update_summary() const {
	Dictionary d;
	d["changed"] = lr_dict(changed_);
	d["dropped_v2"] = lr_dict(dropped_);
	d["demoted"] = lr_dict(demoted_);
	d["v2_new"] = lr_dict(v2_new_);
	d["topo"] = last_topo_;
	return d;
}

bool BeltLaneRouterNative::run_update_core(const Array &parts, bool jn, bool walk_fix, bool build_legacy) {
	const auto t0 = std::chrono::steady_clock::now();
	jn_ = jn;
	walk_fix_ = walk_fix;
	stop_ops_.clear();
	if (build_legacy) {
		lane_ops_.clear();
		lane_recs_.clear();
		v2_ops_.clear();
		v1_ops_.clear();
		pc_.clear();
		lc_.clear();
		unread_ops_.clear();
		circuit_new_.clear();
		pc_seen_.clear();
		lc_seen_.clear();
	}
	bool topo = false;
	if (prep_active_) {
		if (prep_stage_ < 3) {
			prep_step(parts, -1, jn, walk_fix);
		}
		topo = prep_topo_;
		prep_active_ = false;
		prep_parts_ = Array();
		prep_list_.clear();
		prep_stage_ = 0;
		const auto t1 = std::chrono::steady_clock::now();
		if (topo) {
			const size_t n = relink_.v.size();
			for (size_t i = 0; i < n; ++i) {
				const int64_t key = relink_.v[i];
				if (key != LrOrderedSet::TOMB && lanes_.has(key)) {
					link(key);
					++dbg_relinked_;
					seeds_.add(key);
				}
			}
			relink_.clear();
			const size_t m = seeds_.v.size();
			for (size_t i = 0; i < m; ++i) {
				const int64_t seed = seeds_.v[i];
				if (seed != LrOrderedSet::TOMB) {
					route_seed(seed);
				}
			}
			seeds_.clear();
		}
		const auto t2 = std::chrono::steady_clock::now();
		using us = std::chrono::microseconds;
		last_us_[0] = int64_t(std::chrono::duration_cast<us>(t1 - t0).count());
		last_us_[1] = int64_t(std::chrono::duration_cast<us>(t2 - t1).count());
		last_us_[2] = 0;
		last_us_[3] = int64_t(std::chrono::duration_cast<us>(t2 - t0).count());
		last_us_[4] = 0;
		last_us_[5] = dbg_near_;
		last_us_[6] = dbg_wide_;
		last_us_[7] = dbg_relinked_;
		dbg_near_ = dbg_wide_ = dbg_relinked_ = 0;
		last_topo_ = topo;
		return topo;
	}
	changed_.clear();
	dropped_.clear();
	demoted_.clear();
	v2_new_.clear();
	std::vector<int64_t> lst;
	for (int64_t pi = 0; pi < parts.size(); ++pi) {
		const Dictionary m = parts[pi];
		if (m.has("lm") && lr_list(m["lm"], lst)) {
			for (size_t i = 0; i + 12 <= lst.size(); i += 12) {
				Rec rec;
				for (size_t j = 0; j < 12; ++j) {
					rec[j] = lst[i + j];
				}
				const int64_t key = rec[0];
				const Rec *have = lanes_.get(key);
				if (have == nullptr || *have != rec) {
					topo = true;
					lane_add(key, rec);
					changed_.add(key);
				}
			}
		}
		if (m.has("dl") && lr_list(m["dl"], lst)) {
			for (int64_t key : lst) {
				if (lanes_.has(key)) {
					lane_remove(key, true);
					topo = true;
				}
				changed_.erase(key);
				if (v2_erase(key)) {
					lc(key);
					dropped_.add(key);
					pc_touch(key);
				}
				v1_erase(key);
				unread_.erase(key);
				if (build_legacy) {
					unread_ops_.push_back(key);
				}
			}
		}
		if (m.has("of") && lr_list(m["of"], lst)) {
			for (size_t i = 0; i + 1 < lst.size(); i += 2) {
				const int64_t unit = lst[i];
				const bool off = lst[i + 1] != 0;
				if (stopped_v2_) {
					const bool was = stopped_.has(unit);
					if (off != was) {
						if (off) {
							stopped_.set(unit, 1);
						} else {
							stopped_.erase(unit);
						}
						stop_ops_.push_back(unit);
						stop_ops_.push_back(off ? 1 : 0);
					}
				} else if (!circuit_.has(unit)) {
					circuit_.set(unit, 1);
					if (build_legacy) {
						circuit_new_.push_back(unit);
					}
					jdirty_ = true;
					topo = true;
					auto ul = unit_lanes_.find(unit);
					if (ul != unit_lanes_.end()) {
						for (int64_t k2 : ul->second) {
							seeds_.add(k2);
						}
					}
				}
			}
		}
	}
	const auto t1 = std::chrono::steady_clock::now();
	if (topo) {
		route();
	}
	const auto t2 = std::chrono::steady_clock::now();
	using us = std::chrono::microseconds;
	last_us_[0] = int64_t(std::chrono::duration_cast<us>(t1 - t0).count());
	last_us_[1] = int64_t(std::chrono::duration_cast<us>(t2 - t1).count());
	last_us_[2] = 0;
	last_us_[3] = int64_t(std::chrono::duration_cast<us>(t2 - t0).count());
	last_us_[4] = 0;
	last_us_[5] = dbg_near_;
	last_us_[6] = dbg_wide_;
	last_us_[7] = dbg_relinked_;
	dbg_near_ = dbg_wide_ = dbg_relinked_ = 0;
	last_topo_ = topo;
	return topo;
}

void BeltLaneRouterNative::prep_reset() {
	prep_active_ = false;
	prep_parts_ = Array();
	prep_stage_ = 0;
	prep_i_ = 0;
	prep_j_ = 0;
	prep_list_.clear();
	prep_topo_ = false;
}

bool BeltLaneRouterNative::prep_step(const Array &parts, int64_t budget_us, bool jn, bool walk_fix) {
	if (!prep_active_) {
		if (budget_us == 0) {
			return true;
		}
		int64_t lm_total = 0;
		std::vector<int64_t> lst;
		for (int64_t pi = 0; pi < parts.size(); ++pi) {
			const Dictionary m = parts[pi];
			if (m.has("dl") && lr_list(m["dl"], lst) && !lst.empty()) {
				return true;
			}
			if (m.has("of") && lr_list(m["of"], lst)) {
				for (size_t i = 0; i + 1 < lst.size(); i += 2) {
					const bool toggled = stopped_v2_ ? (stopped_.has(lst[i]) != (lst[i + 1] != 0)) : !circuit_.has(lst[i]);
					if (toggled) {
						return true;
					}
				}
			}
			if (m.has("lm") && lr_list(m["lm"], lst)) {
				lm_total += int64_t(lst.size() / 12);
			}
		}
		if (lm_total < 64) {
			return true;
		}
		prep_active_ = true;
		prep_parts_ = parts;
		prep_stage_ = 0;
		prep_i_ = 0;
		prep_j_ = 0;
		prep_list_.clear();
		prep_topo_ = false;
		changed_.clear();
		dropped_.clear();
		demoted_.clear();
		v2_new_.clear();
		visited_.clear();
		jn_ = jn;
		walk_fix_ = walk_fix;
	}
	if (prep_stage_ >= 3) {
		return true;
	}
	const auto t0 = std::chrono::steady_clock::now();
	auto expired = [&]() -> bool {
		if (budget_us < 0) {
			return false;
		}
		const auto now = std::chrono::steady_clock::now();
		return std::chrono::duration_cast<std::chrono::microseconds>(now - t0).count() > budget_us;
	};
	int64_t c = 0;
	std::vector<int64_t> lst;
	while (prep_stage_ == 0) {
		if (prep_i_ >= prep_parts_.size()) {
			prep_stage_ = 1;
			prep_list_.clear();
			for (int64_t k : relink_.v) {
				if (k != LrOrderedSet::TOMB) {
					prep_list_.push_back(k);
				}
			}
			prep_j_ = 0;
			break;
		}
		const Dictionary m = prep_parts_[prep_i_];
		if (!m.has("lm") || !lr_list(m["lm"], lst) || prep_j_ + 11 >= lst.size()) {
			++prep_i_;
			prep_j_ = 0;
			continue;
		}
		Rec rec;
		for (size_t j = 0; j < 12; ++j) {
			rec[j] = lst[prep_j_ + j];
		}
		const int64_t key = rec[0];
		const Rec *have = lanes_.get(key);
		if (have == nullptr || *have != rec) {
			lane_add(key, rec);
			changed_.add(key);
			prep_topo_ = true;
		}
		prep_j_ += 12;
		++c;
		if ((c & 15) == 0 && expired()) {
			return false;
		}
	}
	while (prep_stage_ == 1) {
		if (prep_j_ >= prep_list_.size()) {
			prep_stage_ = 2;
			prep_list_.clear();
			for (int64_t k : seeds_.v) {
				if (k != LrOrderedSet::TOMB) {
					prep_list_.push_back(k);
				}
			}
			prep_j_ = 0;
			break;
		}
		const int64_t key = prep_list_[prep_j_++];
		if (relink_.erase(key) && lanes_.has(key)) {
			link(key);
			++dbg_relinked_;
			seeds_.add(key);
		}
		++c;
		if ((c & 15) == 0 && expired()) {
			return false;
		}
	}
	while (prep_stage_ == 2) {
		if (prep_j_ >= prep_list_.size()) {
			prep_stage_ = 3;
			break;
		}
		const int64_t seed = prep_list_[prep_j_++];
		if (visited_.has(seed) || !lanes_.has(seed)) {
			seeds_.erase(seed);
			continue;
		}
		if (!(jn_ && route_fast(seed))) {
			prep_stage_ = 3;
			break;
		}
		visited_.set(seed, 2);
		seeds_.erase(seed);
		++c;
		if ((c & 15) == 0 && expired()) {
			return false;
		}
	}
	return true;
}

bool BeltLaneRouterNative::needs_idle(const Array &parts) const {
	if (prep_active_ && !changed_.empty()) {
		return true;
	}
	std::vector<int64_t> lst;
	for (int64_t pi = 0; pi < parts.size(); ++pi) {
		const Dictionary m = parts[pi];
		if (m.has("lm") && lr_list(m["lm"], lst)) {
			for (size_t i = 0; i + 12 <= lst.size(); i += 12) {
				const Rec *old = lanes_.get(lst[i]);
				if (old == nullptr) {
					return true;
				}
				for (size_t j = 0; j < 12; ++j) {
					if ((*old)[j] != lst[i + j]) {
						return true;
					}
				}
			}
		}
		if (m.has("dl") && lr_list(m["dl"], lst)) {
			for (int64_t key : lst) {
				if (lanes_.has(key)) {
					return true;
				}
			}
		}
		if (m.has("of") && lr_list(m["of"], lst)) {
			for (size_t i = 0; i + 1 < lst.size(); i += 2) {
				const bool toggled = stopped_v2_ ? (stopped_.has(lst[i]) != (lst[i + 1] != 0)) : !circuit_.has(lst[i]);
				if (toggled) {
					return true;
				}
			}
		}
		if (!unread_.empty() && m.has("sl") && lr_list(m["sl"], lst)) {
			size_t i = 0;
			while (i + 2 < lst.size()) {
				const int64_t key0 = lst[i];
				if (unread_.has(key0) && on_v2_.has(key0)) {
					return true;
				}
				const int64_t cnt = lst[i + 2];
				if (!wirecount::fits(cnt, int64_t(i + 3), int64_t(lst.size()), 4)) {
					break;
				}
				i += 3 + size_t(cnt) * 4;
			}
		}
	}
	return false;
}

static PackedInt64Array lr_ordered_packed(const LrOrderedSet &s) {
	PackedInt64Array out;
	out.resize(int64_t(s.size()));
	int64_t *w = out.ptrw();
	int64_t j = 0;
	for (int64_t k : s.v) {
		if (k != LrOrderedSet::TOMB && j < out.size()) {
			w[j++] = k;
		}
	}
	return out;
}

PackedInt64Array BeltLaneRouterNative::v2_keys() const { return lr_ordered_packed(on_v2_); }
PackedInt64Array BeltLaneRouterNative::v1_keys() const { return lr_ordered_packed(on_v1_); }
PackedInt64Array BeltLaneRouterNative::lane_keys() const { return lr_ordered_packed(lane_keys_); }
PackedInt64Array BeltLaneRouterNative::changed_keys() const { return lr_ordered_packed(changed_); }
PackedInt64Array BeltLaneRouterNative::dropped_v2_keys() const { return lr_ordered_packed(dropped_); }
PackedInt64Array BeltLaneRouterNative::demoted_keys() const { return lr_ordered_packed(demoted_); }
PackedInt64Array BeltLaneRouterNative::v2_new_keys() const { return lr_ordered_packed(v2_new_); }
PackedInt64Array BeltLaneRouterNative::last_patch_keys() const { return lr_packed(last_patch_keys_); }

PackedInt64Array BeltLaneRouterNative::lane_rec(int64_t key) const {
	const Rec *r = lanes_.get(key);
	if (r == nullptr) {
		return PackedInt64Array();
	}
	PackedInt64Array out;
	out.resize(12);
	std::memcpy(out.ptrw(), r->data(), 12 * sizeof(int64_t));
	return out;
}

bool BeltLaneRouterNative::v2_changed() const {
	if (!dropped_.empty() || !demoted_.empty() || !v2_new_.empty()) {
		return true;
	}
	for (int64_t k : changed_.v) {
		if (k != LrOrderedSet::TOMB && on_v2_.has(k)) {
			return true;
		}
	}
	return false;
}

PackedInt64Array BeltLaneRouterNative::last_stats() const {
	PackedInt64Array out;
	out.resize(8);
	for (int i = 0; i < 8; ++i) {
		out.set(i, last_us_[size_t(i)]);
	}
	return out;
}

PackedInt64Array BeltLaneRouterNative::stop_ops() const {
	return lr_packed(stop_ops_);
}

std::array<int64_t, 6> BeltLaneRouterNative::piece_of(int64_t key, bool jn) const {
	const Rec &r = lanes_.at(key);
	const int64_t kind = r[1];
	int64_t shape = SHAPE_STRAIGHT;
	if (kind == CURVE) {
		shape = SHAPE_CURVE;
	} else if (kind == UG_HIDDEN) {
		shape = SHAPE_HIDDEN;
	} else if (kind == LOADER) {
		shape = SHAPE_LOADER;
	} else if (kind == OTHER) {
		shape = SHAPE_OTHER;
	}
	auto nx = next_.find(key);
	int64_t nxt = (nx == next_.end()) ? -1 : nx->second;
	const bool is_out = out_.has(key);
	const bool is_side = side_.count(key) > 0;
	if (nxt >= 0 && !on_v2_.has(nxt)) {
		nxt = -1;
	}
	int64_t end = (is_out || (kind == LOADER && nxt < 0)) ? END_SINK : END_DEAD;
	if (jn && (kind == SPLIT_IN || kind == SPLIT_OUT)) {
		shape = SHAPE_SPLITTER;
		if (kind == SPLIT_IN) {
			nxt = -1;
			end = END_SPLIT;
		}
	} else if (jn && is_side) {
		nxt = -1;
		end = END_SIDE;
	}
	return { key, std::max<int64_t>(1, r[2]), std::max<int64_t>(1, r[3]), nxt, end, shape };
}

PackedInt64Array BeltLaneRouterNative::build_rebuild_pieces(bool jn) {
	pc_idx_.clear();
	pc_recs_.clear();
	pc_free_.clear();
	std::vector<int64_t> pieces;
	pieces.reserve(on_v2_.size() * 6);
	for (int64_t key : on_v2_.v) {
		if (key == LrOrderedSet::TOMB || !lanes_.has(key)) {
			continue;
		}
		const auto pr = piece_of(key, jn);
		const uint32_t slot = uint32_t(pc_recs_.size());
		pc_recs_.push_back(pr);
		pc_idx_.set(key, slot);
		pieces.insert(pieces.end(), pr.begin(), pr.end());
	}
	pc_dirty_.clear();
	pc_ok_ = true;
	last_patch_keys_.clear();
	return lr_packed(pieces);
}

Array BeltLaneRouterNative::build_patch_pieces(bool jn, int patch_mode, bool include_gone) {
	std::vector<int64_t> chg, keys, removed;
	int64_t miss = 0;
	auto pc_set = [&](int64_t k, const std::array<int64_t, 6> &pr) {
		const uint32_t *p = pc_idx_.get(k);
		if (p != nullptr) {
			pc_recs_[*p] = pr;
			return;
		}
		uint32_t slot;
		if (!pc_free_.empty()) {
			slot = pc_free_.back();
			pc_free_.pop_back();
			pc_recs_[slot] = pr;
		} else {
			slot = uint32_t(pc_recs_.size());
			pc_recs_.push_back(pr);
		}
		pc_idx_.set(k, slot);
	};
	if (include_gone) {
		auto drop_gone = [&](const LrOrderedSet &s) {
			for (int64_t k : s.v) {
				if (k == LrOrderedSet::TOMB) {
					continue;
				}
				const uint32_t *p = pc_idx_.get(k);
				if (p != nullptr) {
					pc_free_.push_back(*p);
					pc_idx_.erase(k);
					removed.push_back(k);
				}
			}
		};
		drop_gone(dropped_);
		drop_gone(demoted_);
	}
	auto process_key = [&](int64_t key, bool check_miss) {
		if (!on_v2_.has(key) || !lanes_.has(key)) {
			return;
		}
		const auto pr = piece_of(key, jn);
		const uint32_t *p = pc_idx_.get(key);
		if (p == nullptr || pc_recs_[*p] != pr || changed_.has(key)) {
			if (check_miss && !pc_dirty_.has(key) && !changed_.has(key)) {
				++miss;
			}
			pc_set(key, pr);
			chg.insert(chg.end(), pr.begin(), pr.end());
			keys.push_back(key);
		}
	};
	if (patch_mode == 2) {
		LrOrderedSet seen;
		for (int64_t k : on_v2_.v) {
			if (k != LrOrderedSet::TOMB && seen.add(k)) {
				process_key(k, true);
			}
		}
		for (int64_t k : pc_dirty_.v) {
			if (k != LrOrderedSet::TOMB && seen.add(k)) {
				process_key(k, true);
			}
		}
	} else {
		for (int64_t k : pc_dirty_.v) {
			if (k != LrOrderedSet::TOMB) {
				process_key(k, false);
			}
		}
	}
	for (int64_t k : changed_.v) {
		if (k != LrOrderedSet::TOMB && on_v2_.has(k) && !pc_dirty_.has(k) && lanes_.has(k)) {
			const auto pr = piece_of(k, jn);
			pc_set(k, pr);
			chg.insert(chg.end(), pr.begin(), pr.end());
			keys.push_back(k);
		}
	}
	pc_dirty_.clear();
	last_patch_keys_ = keys;
	bool jd = jdirty_ || !jn;
	if (!jd) {
		for (int64_t k : keys) {
			if (junction_touch(k)) {
				jd = true;
				break;
			}
		}
	}
	if (!jd && !removed.empty()) {
		jd = true;
	}
	Array out;
	out.push_back(lr_packed(chg));
	out.push_back(lr_packed(keys));
	out.push_back(lr_packed(removed));
	out.push_back(jd);
	out.push_back(miss);
	return out;
}

int64_t BeltLaneRouterNative::side_n(int64_t key, int64_t tgt) const {
	const Rec &a = lanes_.at(key);
	const Rec &r = lanes_.at(tgt);
	const int64_t vx = std::llabs(r[4] - r[8]);
	const int64_t vy = std::llabs(r[5] - r[9]);
	const int64_t at = (vx > vy) ? std::llabs(r[4] - a[4]) : std::llabs(r[5] - a[5]);
	const int64_t hi = std::max<int64_t>(0, r[2] - 1);
	return std::clamp<int64_t>(at, 0, hi);
}

Array BeltLaneRouterNative::build_junctions(bool jn, bool outprio_observed) {
	jsides_.clear();
	const std::vector<int64_t> prev_jflat = jflat_;
	jflat_.clear();
	int64_t joins = 0;
	if (jn) {
		for (int64_t unit : split_units_.v) {
			if (unit == LrOrderedSet::TOMB) {
				continue;
			}
			const bool is_ls = lane_splitter(unit);
			if (is_ls && !lane_splitter_v2_) {
				continue;
			}
			int64_t extra = 0;
			auto ul = unit_lanes_.find(unit);
			if (ul != unit_lanes_.end()) {
				for (int64_t q : ul->second) {
					const Rec *rq = lanes_.get(q);
					if (rq != nullptr && (*rq)[1] == SPLIT_IN) {
						extra = (*rq)[10];
						break;
					}
				}
			}
			int64_t ip, op, flt;
			int64_t mode = MODE_RULE;
			if (extra <= -10) {
				// An exact quality / comparator filter (hello `sf`): -(1 + inp + 3 * out + 9 * (mask + 256 * item id)).
				const int64_t v = -extra - 1;
				ip = v % 3 - 1;
				op = (v / 3) % 3 - 1;
				const int64_t f = v / 9;
				flt = ((f / 256) & lines_v2::FILTER_ID_MASK) | ((f % 256) << lines_v2::FILTER_QUALITY_SHIFT);
			} else if (extra < 0) {
				// Complex quality/comparator filter sentinel: extra = -(1 + inp + 3 * out).
				const int64_t v = -extra - 1;
				ip = v % 3 - 1;
				op = (v / 3) % 3 - 1;
				flt = 0;
				mode = MODE_OBSERVED;
			} else {
				ip = extra % 3 - 1;
				op = (extra / 3) % 3 - 1;
				flt = extra / 9;
				if (op >= 0 && flt == 0) {
					mode = outprio_observed ? MODE_OBSERVED : MODE_UNSURE;
				}
			}
			const int64_t nsides = is_ls ? 1 : 2;
			for (int64_t s = 0; s < nsides; ++s) {
				int64_t keys[4];
				if (is_ls) {
					keys[0] = unit * 8 + 1;
					keys[1] = unit * 8 + 2;
					keys[2] = unit * 8 + 3;
					keys[3] = unit * 8 + 4;
				} else {
					keys[0] = unit * 8 + 1 + s;
					keys[1] = unit * 8 + 3 + s;
					keys[2] = unit * 8 + 5 + s;
					keys[3] = unit * 8 + 7 + s;
				}
				bool full = true;
				for (int q = 0; q < 4; ++q) {
					if (!on_v2_.has(keys[q])) {
						keys[q] = -1;
						full = false;
					}
				}
				if (keys[0] < 0 && keys[1] < 0) {
					continue;
				}
				const int64_t row[11] = { 1, unit, s, keys[0], keys[1], keys[2], keys[3], ip, op, flt, mode };
				jflat_.insert(jflat_.end(), row, row + 11);
				if (full) {
					jsides_.add(unit * 2 + s);
				}
			}
		}
		std::vector<int64_t> main_order;
		std::unordered_map<int64_t, std::vector<std::pair<int64_t, int64_t>>> by_main;
		for (int64_t key : side_keys_.v) {
			if (key == LrOrderedSet::TOMB) {
				continue;
			}
			auto sit = side_.find(key);
			if (sit == side_.end()) {
				continue;
			}
			const int64_t tgt = sit->second;
			if (!on_v2_.has(key) || !on_v2_.has(tgt) || !lanes_.has(key) || !lanes_.has(tgt)) {
				continue;
			}
			auto mit = by_main.find(tgt);
			if (mit == by_main.end()) {
				main_order.push_back(tgt);
				mit = by_main.emplace(tgt, std::vector<std::pair<int64_t, int64_t>>{}).first;
			}
			mit->second.emplace_back(side_n(key, tgt), key);
		}
		for (int64_t tgt : main_order) {
			auto &lst = by_main[tgt];
			std::sort(lst.begin(), lst.end());
			const Rec *tr = lanes_.get(tgt);
			const bool on_ug = tr != nullptr && (*tr)[1] == UG_VISIBLE;
			for (size_t i = 0; i < lst.size(); ++i) {
				int64_t n = lst[i].first;
				int64_t mode = on_ug ? MODE_OBSERVED : MODE_RULE;
				if (on_ug && ug_join_) {
					// The visible half is 128 long and only one lane of a side belt meets it: at 60 on an entrance (the
					// belt's back half), at 68 on an exit (its front half), where it lands as from 67 (measured, alone or not)
					mode = n < 64 ? MODE_UG_IN : MODE_UG_OUT;
					n -= mode == MODE_UG_OUT ? 1 : 0;
				} else if (lst.size() > 1 && i == 0) {
					n -= 1;
				}
				const int64_t row[6] = { 2, lst[i].second, tgt, n, 63, mode };
				jflat_.insert(jflat_.end(), row, row + 6);
				++joins;
			}
		}
	}
	jdirty_ = false;
	Array out;
	out.push_back(lr_packed(jflat_));
	out.push_back(int64_t(jsides_.size()));
	out.push_back(joins);
	out.push_back(prev_jflat != jflat_);
	return out;
}

int64_t BeltLaneRouterNative::sync_line_cache() {
	if (lc_full_) {
		lc_full_ = false;
		lc_dirty_.clear();
		lc_keys_.clear();
		lc_x_.clear();
		lc_y_.clear();
		lc_idx_.clear();
		lc_keys_.reserve(on_v2_.size());
		lc_x_.reserve(on_v2_.size());
		lc_y_.reserve(on_v2_.size());
		for (int64_t key : on_v2_.v) {
			if (key == LrOrderedSet::TOMB) {
				continue;
			}
			const Rec *r = lanes_.get(key);
			if (r == nullptr) {
				continue;
			}
			const uint32_t at = uint32_t(lc_keys_.size());
			lc_idx_.set(key, at);
			lc_keys_.push_back(key);
			lc_x_.push_back(float((*r)[6]) / 256.0f);
			lc_y_.push_back(float((*r)[7]) / 256.0f);
		}
		return int64_t(lc_keys_.size());
	}
	for (int64_t key : lc_dirty_.v) {
		if (key == LrOrderedSet::TOMB) {
			continue;
		}
		const Rec *r = lanes_.get(key);
		const bool want = on_v2_.has(key) && r != nullptr;
		const uint32_t *pit = lc_idx_.get(key);
		if (want) {
			uint32_t at;
			if (pit == nullptr) {
				at = uint32_t(lc_keys_.size());
				lc_idx_.set(key, at);
				lc_keys_.push_back(key);
				lc_x_.push_back(0.0f);
				lc_y_.push_back(0.0f);
			} else {
				at = *pit;
			}
			lc_x_[at] = float((*r)[6]) / 256.0f;
			lc_y_[at] = float((*r)[7]) / 256.0f;
		} else if (pit != nullptr) {
			const uint32_t at = *pit;
			const uint32_t last = uint32_t(lc_keys_.size() - 1);
			if (at != last) {
				const int64_t lk = lc_keys_[last];
				lc_keys_[at] = lk;
				lc_x_[at] = lc_x_[last];
				lc_y_[at] = lc_y_[last];
				lc_idx_.set(lk, at);
			}
			lc_keys_.resize(last);
			lc_x_.resize(last);
			lc_y_.resize(last);
			lc_idx_.erase(key);
		}
	}
	lc_dirty_.clear();
	return int64_t(lc_keys_.size());
}

Array BeltLaneRouterNative::drop_point(double x, double y) const {
	double best_d = 154.0 * 154.0;
	Array best;
	for (int64_t key : on_v2_.v) {
		if (key == LrOrderedSet::TOMB) {
			continue;
		}
		const Rec *pm = lanes_.get(key);
		if (pm == nullptr || (*pm)[1] == UG_HIDDEN) {
			continue;
		}
		const Rec &m = *pm;
		if (std::abs(double(m[6]) - x) > 512.0 || std::abs(double(m[7]) - y) > 512.0) {
			continue;
		}
		const double half = double(std::max<int64_t>(m[2], 1)) * 0.5;
		for (int s = 0; s < 2; ++s) {
			const double ax = double(s == 0 ? m[4] : m[6]);
			const double ay = double(s == 0 ? m[5] : m[7]);
			const double dx = double(s == 0 ? m[6] : m[8]) - ax;
			const double dy = double(s == 0 ? m[7] : m[9]) - ay;
			const double ll = dx * dx + dy * dy;
			double f = ll > 0.0 ? ((x - ax) * dx + (y - ay) * dy) / ll : 0.0;
			f = std::clamp(f, 0.0, 1.0);
			const double qx = ax + dx * f;
			const double qy = ay + dy * f;
			const double d2 = (qx - x) * (qx - x) + (qy - y) * (qy - y);
			if (d2 < best_d) {
				best_d = d2;
				best.clear();
				best.push_back(key);
				best.push_back(half * (double(s) + f));
				best.push_back(qx / 256.0);
				best.push_back(qy / 256.0);
			}
		}
	}
	return best;
}

Vector2 BeltLaneRouterNative::lane_point(int64_t key, double pos) const {
	const Rec *pm = lanes_.get(key);
	if (pm == nullptr) {
		return Vector2();
	}
	const Rec &m = *pm;
	const double denom = double(std::max<int64_t>(m[2], 1));
	const double f = std::clamp(pos / denom, 0.0, 1.0);
	const double x = double(m[4]) + (double(m[8]) - double(m[4])) * f;
	const double y = double(m[5]) + (double(m[9]) - double(m[5])) * f;
	return Vector2(float(x / 256.0), float(y / 256.0));
}

PackedInt64Array BeltLaneRouterNative::split_units() const {
	return lr_pack(split_units_);
}

PackedInt64Array BeltLaneRouterNative::unit_lanes(int64_t unit) const {
	auto ul = unit_lanes_.find(unit);
	return ul == unit_lanes_.end() ? PackedInt64Array() : lr_packed(ul->second);
}

PackedInt64Array BeltLaneRouterNative::sides() const {
	std::vector<int64_t> out;
	for (int64_t k : side_keys_.v) {
		if (k != LrOrderedSet::TOMB) {
			out.push_back(k);
			out.push_back(side_.at(k));
		}
	}
	return lr_packed(out);
}

PackedInt64Array BeltLaneRouterNative::link_of(int64_t key) const {
	auto nx = next_.find(key);
	const std::vector<int64_t> out{ nx == next_.end() ? -1 : nx->second, out_.has(key) ? 1 : 0, side_.count(key) ? 1 : 0 };
	return lr_packed(out);
}

bool BeltLaneRouterNative::junction_touch(int64_t key) const {
	return split_units_.has((key - 1) / 8) || side_.count(key) > 0 || side_in_.count(key) > 0;
}

} // namespace godot
