// SPDX-License-Identifier: GPL-3.0-or-later
#include "overboard_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cmath>

namespace godot {

namespace {
// Factorio's utility constant ejected_item_friction.
constexpr double FRICTION = 0.999;
constexpr double TICKS = 60.0;
} // namespace

void OverboardNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("put", "kind", "at", "velocity", "born", "ends", "yaw"), &OverboardNative::put);
	ClassDB::bind_method(D_METHOD("step", "tick", "height"), &OverboardNative::step);
	ClassDB::bind_method(D_METHOD("turns"), &OverboardNative::turns);
	ClassDB::bind_method(D_METHOD("count"), &OverboardNative::count);
	ClassDB::bind_method(D_METHOD("clear"), &OverboardNative::clear);
}

size_t OverboardNative::KeyHash::operator()(const Key &p_key) const {
	// Places come in 1/256 of a tile. (The velocity, the same for nearly all of a kind, is left to ==.)
	const uint64_t parts[3] = { (uint64_t)p_key.kind, (uint64_t)std::llround(p_key.at.x * 256.0), (uint64_t)std::llround(p_key.at.y * 256.0) };
	uint64_t h = (uint64_t)p_key.born * 0x9E3779B97F4A7C15ull;
	for (const uint64_t part : parts) {
		h = (h ^ part) * 0x9E3779B97F4A7C15ull;
		h ^= h >> 32;
	}
	return (size_t)h;
}

bool OverboardNative::put(int64_t p_kind, const Vector2 &p_at, const Vector2 &p_velocity, int64_t p_born, int64_t p_ends, double p_yaw) {
	const Vector2 velocity = p_velocity / (real_t)TICKS;
	const Item item = { p_kind, p_born, p_ends, p_at, velocity, p_yaw };
	if (!known_.insert(key_of(item)).second) {
		return false;
	}
	items_.push_back(item);
	return true;
}

Dictionary OverboardNative::step(double p_tick, double p_height) {
	size_t kept = 0;
	for (size_t i = 0; i < items_.size(); i++) {
		if ((double)items_[i].ends <= p_tick) {
			known_.erase(key_of(items_[i]));
		} else {
			items_[kept++] = items_[i];
		}
	}
	items_.resize(kept);
	Dictionary places;
	turns_.clear(); // (a new one put here would leak: dict_set.h)
	for (const Item &it : items_) {
		const double age = p_tick - (double)it.born;
		if (age < 0.0) {
			continue; // (the drawn clock runs a little behind the game's)
		}
		if (!places.has(it.kind)) {
			places[it.kind] = Array();
			turns_[it.kind] = Array();
		}
		// The sum of FRICTION^0 to FRICTION^(age - 1), run on between two ticks.
		const Vector2 at = it.at + it.velocity * (real_t)((1.0 - std::pow(FRICTION, age)) / (1.0 - FRICTION));
		// (Arrays in a Dictionary are shared, not copied.)
		Array spots = places[it.kind];
		Array yaws = turns_[it.kind];
		spots.push_back(Vector3(at.x, (real_t)p_height, at.y));
		yaws.push_back(it.yaw);
	}
	return places;
}

void OverboardNative::clear() {
	items_.clear();
	known_.clear();
	turns_.clear();
}

} // namespace godot
