// SPDX-License-Identifier: GPL-3.0-or-later
#include "standing_fx_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>

using namespace godot;

namespace {

inline int64_t key_of(int p_cx, int p_cy) {
	return (static_cast<int64_t>(p_cx) << 32) | static_cast<uint32_t>(p_cy);
}

inline uint32_t mix(uint32_t p_a, uint32_t p_b) {
	uint32_t h = p_a ^ (p_b + 0x9E3779B9u + (p_a << 6) + (p_a >> 2));
	h ^= h >> 16;
	h *= 0x7FEB352Du;
	h ^= h >> 15;
	h *= 0x846CA68Bu;
	h ^= h >> 16;
	return h;
}

// 0 to 1, a number of its own for each `p_what` of a seed.
inline float unit(uint32_t p_seed, uint32_t p_what) {
	return static_cast<float>(mix(p_seed, p_what) >> 8) * (1.0f / 16777216.0f);
}

inline float between(float p_from, float p_to, float p_t) {
	return p_from + (p_to - p_from) * p_t;
}

// A full group is cut again once the focus has gone this far (tiles).
constexpr float CUT_AGAIN = 12.0f;

} // namespace

bool StandingFxNative::Row::operator==(const Row &p_other) const {
	return group == p_other.group && std::equal(v, v + STRIDE, p_other.v);
}

void StandingFxNative::clear() {
	cards_.clear();
	children_.clear();
	kinds_.clear();
	chunks_.clear();
	changed_.clear();
	full_.clear();
}

void StandingFxNative::clear_chunks() {
	for (const auto &entry : chunks_) {
		mark(entry.second);
	}
	chunks_.clear();
}

int StandingFxNative::add_card(int p_kind, int p_variation, const PackedInt32Array &p_groups, const PackedFloat32Array &p_params,
		const PackedFloat32Array &p_positions, int p_parent) {
	if (p_params.size() != 20 || p_variation < 0 || p_parent >= static_cast<int>(cards_.size())) {
		return -1;
	}
	Card card;
	card.variation = p_variation;
	card.parent = p_parent;
	std::copy(p_params.ptr(), p_params.ptr() + 20, card.p);
	card.positions.assign(p_positions.ptr(), p_positions.ptr() + (p_positions.size() / 2) * 2);
	std::vector<int32_t> layers;
	for (int64_t i = 0; i <= p_groups.size(); i++) {
		const int32_t g = i < p_groups.size() ? p_groups[i] : -1;
		if (g >= 0) {
			layers.push_back(g);
			if (static_cast<size_t>(g) >= changed_.size()) {
				changed_.resize(static_cast<size_t>(g) + 1, 0);
				full_.resize(static_cast<size_t>(g) + 1, 0.0f);
			}
		} else if (!layers.empty()) {
			card.pictures.push_back(layers);
			layers.clear();
		}
	}
	const int32_t at = static_cast<int32_t>(cards_.size());
	cards_.push_back(card);
	children_.emplace_back();
	Kind &kind = kinds_[p_kind];
	kind.variations = std::max(kind.variations, p_variation + 1);
	if (p_parent >= 0) {
		children_[static_cast<size_t>(p_parent)].push_back(at);
	} else {
		kind.cards.push_back(at);
	}
	return at;
}

void StandingFxNative::set_variations(int p_kind, int p_count) {
	Kind &kind = kinds_[p_kind];
	kind.variations = std::max(kind.variations, p_count);
}

void StandingFxNative::mark(const std::vector<Row> &p_rows) {
	for (const Row &row : p_rows) {
		changed_[static_cast<size_t>(row.group)] = 1;
	}
}

void StandingFxNative::lay(int32_t p_card, const Place &p_at, float p_ox, float p_oy, float p_oz, float p_phase, uint32_t p_seed, std::vector<Row> &r_rows) const {
	const Card &card = cards_[static_cast<size_t>(p_card)];
	const float *p = card.p;
	const int lo = std::max(0, static_cast<int>(p[0]));
	const int hi = std::max(lo, static_cast<int>(p[1]));
	const uint32_t base = mix(p_seed, static_cast<uint32_t>(p_card));
	const int n = std::min(64, lo + static_cast<int>(unit(base, 1) * static_cast<float>(hi - lo + 1)));
	const bool lies = p[18] > 0.5f;
	const float period = p[16];
	const float phase = p_phase >= 0.0f ? p_phase : unit(base, 2) * 3600.0f;
	for (int i = 0; i < n; i++) {
		const uint32_t seed = mix(base, 100u + static_cast<uint32_t>(i));
		float ox = p_ox, oy = p_oy, oz = p_oz;
		if (p[19] < 0.5f) {
			const size_t pairs = card.positions.size() / 2;
			if (pairs > 0) {
				const size_t k = std::min(pairs - 1, static_cast<size_t>(unit(seed, 3) * static_cast<float>(pairs)));
				ox += card.positions[k * 2];
				oy += card.positions[k * 2 + 1];
			}
			ox += between(p[2], p[3], unit(seed, 4));
			oy += between(p[4], p[5], unit(seed, 5));
		}
		oz += between(p[6], p[7], unit(seed, 6));
		const float scale = between(p[8], p[9], unit(seed, 7));
		if (!card.pictures.empty()) {
			const size_t pic = std::min(card.pictures.size() - 1, static_cast<size_t>(unit(seed, 8) * static_cast<float>(card.pictures.size())));
			// Factorio's y is the screen's: far north of its foot is up the trunk or the chimney, a little is on the ground.
			const bool above = !lies && oy < -0.5f;
			Row row;
			float *v = row.v;
			v[0] = ox;
			v[4] = oz + (above ? -oy : 0.0f);
			v[8] = above ? 0.0f : oy;
			v[1] = between(p[10], p[11], unit(seed, 9));
			v[5] = between(p[14], p[15], unit(seed, 10));
			v[9] = between(p[12], p[13], unit(seed, 11));
			v[2] = scale;
			v[6] = period > 0.0f ? phase - p[17] * static_cast<float>(i) + 3600.0f : phase + unit(seed, 12) * 60.0f;
			v[10] = unit(seed, 13);
			v[3] = p_at.x;
			v[7] = lies ? p_at.lies : p_at.stands;
			v[11] = p_at.z;
			for (int32_t group : card.pictures[pic]) {
				row.group = group;
				r_rows.push_back(row);
			}
		}
		for (int32_t child : children_[static_cast<size_t>(p_card)]) {
			lay(child, p_at, ox, oy, oz, -1.0f, seed, r_rows);
		}
	}
}

void StandingFxNative::set_chunk(int p_cx, int p_cy, const PackedInt32Array &p_kinds, const PackedFloat32Array &p_places) {
	std::vector<Row> rows;
	const int64_t n = std::min<int64_t>(p_kinds.size(), p_places.size() / 4);
	for (int64_t i = 0; i < n; i++) {
		const auto found = kinds_.find(p_kinds[i]);
		if (found == kinds_.end()) {
			continue;
		}
		Place at;
		at.x = p_places[i * 4];
		at.z = p_places[i * 4 + 1];
		at.stands = p_places[i * 4 + 2];
		at.lies = p_places[i * 4 + 3];
		const uint32_t seed = mix(static_cast<uint32_t>(static_cast<int32_t>(std::floor(at.x * 8.0f))),
				static_cast<uint32_t>(static_cast<int32_t>(std::floor(at.z * 8.0f))));
		const Kind &kind = found->second;
		const int32_t variation = static_cast<int32_t>(mix(seed, 77u) % static_cast<uint32_t>(std::max(1, kind.variations)));
		for (int32_t card : kind.cards) {
			if (cards_[static_cast<size_t>(card)].variation == variation) {
				lay(card, at, 0.0f, 0.0f, 0.0f, -1.0f, seed, rows);
			}
		}
	}
	std::stable_sort(rows.begin(), rows.end(), [](const Row &a, const Row &b) { return a.group < b.group; });
	std::vector<Row> &had = chunks_[key_of(p_cx, p_cy)];
	if (had == rows) {
		return; // something else was built there
	}
	mark(had);
	mark(rows);
	had.swap(rows);
}

void StandingFxNative::drop_chunk(int p_cx, int p_cy) {
	const auto found = chunks_.find(key_of(p_cx, p_cy));
	if (found != chunks_.end()) {
		mark(found->second);
		chunks_.erase(found);
	}
}

bool StandingFxNative::has_chunk(int p_cx, int p_cy) const {
	return chunks_.count(key_of(p_cx, p_cy)) != 0;
}

void StandingFxNative::set_focus(float p_x, float p_z) {
	focus_x_ = p_x;
	focus_z_ = p_z;
	if (std::hypot(p_x - cut_x_, p_z - cut_z_) < CUT_AGAIN) {
		return;
	}
	cut_x_ = p_x;
	cut_z_ = p_z;
	for (size_t g = 0; g < full_.size(); g++) {
		if (full_[g] > 0.0f) {
			changed_[g] = 1;
		}
	}
}

PackedInt32Array StandingFxNative::take_changed() {
	PackedInt32Array out;
	for (size_t g = 0; g < changed_.size(); g++) {
		if (changed_[g] != 0) {
			changed_[g] = 0;
			out.push_back(static_cast<int32_t>(g));
		}
	}
	return out;
}

PackedFloat32Array StandingFxNative::build(int p_group) {
	PackedFloat32Array out;
	if (p_group < 0 || static_cast<size_t>(p_group) >= full_.size()) {
		return out;
	}
	std::vector<const Row *> rows;
	for (const auto &entry : chunks_) {
		const std::vector<Row> &all = entry.second;
		auto it = std::lower_bound(all.begin(), all.end(), p_group, [](const Row &a, int32_t g) { return a.group < g; });
		for (; it != all.end() && it->group == p_group; ++it) {
			rows.push_back(&*it);
		}
	}
	full_[static_cast<size_t>(p_group)] = 0.0f;
	if (rows.size() > static_cast<size_t>(MOST)) {
		const auto away = [this](const Row *r) {
			const float dx = r->v[3] - focus_x_;
			const float dz = r->v[11] - focus_z_;
			return dx * dx + dz * dz;
		};
		std::nth_element(rows.begin(), rows.begin() + MOST, rows.end(), [&away](const Row *a, const Row *b) { return away(a) < away(b); });
		// (The element at MOST is the nearest of those left out; a card's own offsets are not in its place.)
		full_[static_cast<size_t>(p_group)] = std::max(1.0f, std::sqrt(away(rows[static_cast<size_t>(MOST)])));
		rows.resize(static_cast<size_t>(MOST));
	}
	out.resize(static_cast<int64_t>(rows.size()) * STRIDE);
	float *w = out.ptrw();
	for (const Row *row : rows) {
		w = std::copy(row->v, row->v + STRIDE, w);
	}
	return out;
}

float StandingFxNative::kept_reach(int p_group) const {
	return p_group >= 0 && static_cast<size_t>(p_group) < full_.size() ? full_[static_cast<size_t>(p_group)] : 0.0f;
}

PackedInt32Array StandingFxNative::decor_hits(const Array &p_list, const PackedInt32Array &p_ids) const {
	PackedInt32Array out;
	const int64_t n = p_list.size() / 4;
	for (int64_t i = 0; i < n; i++) {
		const int64_t id = static_cast<int64_t>(p_list[i * 4]);
		for (int64_t k = 0; k < p_ids.size(); k++) {
			if (p_ids[k] == id) {
				out.push_back(static_cast<int32_t>(k));
				out.push_back(static_cast<int32_t>(static_cast<int64_t>(p_list[i * 4 + 1])));
				out.push_back(static_cast<int32_t>(static_cast<int64_t>(p_list[i * 4 + 2])));
				break;
			}
		}
	}
	return out;
}

void StandingFxNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("clear"), &StandingFxNative::clear);
	ClassDB::bind_method(D_METHOD("clear_chunks"), &StandingFxNative::clear_chunks);
	ClassDB::bind_method(D_METHOD("add_card", "kind", "variation", "groups", "params", "positions", "parent"), &StandingFxNative::add_card);
	ClassDB::bind_method(D_METHOD("set_variations", "kind", "count"), &StandingFxNative::set_variations);
	ClassDB::bind_method(D_METHOD("set_chunk", "cx", "cy", "kinds", "places"), &StandingFxNative::set_chunk);
	ClassDB::bind_method(D_METHOD("drop_chunk", "cx", "cy"), &StandingFxNative::drop_chunk);
	ClassDB::bind_method(D_METHOD("has_chunk", "cx", "cy"), &StandingFxNative::has_chunk);
	ClassDB::bind_method(D_METHOD("set_focus", "x", "z"), &StandingFxNative::set_focus);
	ClassDB::bind_method(D_METHOD("take_changed"), &StandingFxNative::take_changed);
	ClassDB::bind_method(D_METHOD("build", "group"), &StandingFxNative::build);
	ClassDB::bind_method(D_METHOD("kept_reach", "group"), &StandingFxNative::kept_reach);
	ClassDB::bind_method(D_METHOD("card_count"), &StandingFxNative::card_count);
	ClassDB::bind_method(D_METHOD("decor_hits", "list", "ids"), &StandingFxNative::decor_hits);
}
