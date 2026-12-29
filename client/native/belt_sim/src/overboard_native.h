#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// OverboardNative: where the items thrown off a space platform are (world/platform_edge.gd). Factorio keeps only where
// and when each was launched and how fast; every tick its movement shrinks to FRICTION of what it was.
//
// Owner: one world/platform_edge.gd. Main thread only.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/vector2.hpp>

#include <cstdint>
#include <unordered_set>
#include <vector>

namespace godot {

class OverboardNative : public RefCounted {
	GDCLASS(OverboardNative, RefCounted)

public:
	// An item of kind `kind` (item_cards.gd's key) launched from `at` (tiles) at `velocity` (tiles a second) on tick
	// `born`, gone on tick `ends`. False when it is known already.
	bool put(int64_t kind, const Vector2 &at, const Vector2 &velocity, int64_t born, int64_t ends, double yaw);
	// Forgets those that are gone at `tick`, and places the rest there: kind -> [Vector3, ...], at `height`.
	Dictionary step(double tick, double height);
	// The turns of the items step() placed last, in the same order: kind -> [radians, ...]. The next step() empties it.
	Dictionary turns() const { return turns_; }
	int64_t count() const { return (int64_t)items_.size(); }
	void clear();

protected:
	static void _bind_methods();

private:
	struct Item {
		int64_t kind;
		int64_t born;
		int64_t ends;
		Vector2 at;
		Vector2 velocity; // tiles a tick
		double yaw;
	};
	// Which item it is: the bridge sends all of them again now and then.
	struct Key {
		int64_t kind;
		int64_t born;
		Vector2 at;
		Vector2 velocity;
		bool operator==(const Key &p_other) const {
			return born == p_other.born && kind == p_other.kind && at == p_other.at && velocity == p_other.velocity;
		}
	};
	struct KeyHash {
		size_t operator()(const Key &p_key) const;
	};
	static Key key_of(const Item &p_item) { return { p_item.kind, p_item.born, p_item.at, p_item.velocity }; }

	std::vector<Item> items_;
	std::unordered_set<Key, KeyHash> known_; // of items_
	Dictionary turns_;
};

} // namespace godot
