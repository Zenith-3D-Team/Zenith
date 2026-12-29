#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// TreeSmokeNative: every frame's part of the fires on trees (scripts/world/tree_burns.gd): which of them let a puff of
// smoke go now, and which are over. The numbers come from scripts/fx/tree_fire.gd (setup), times are in seconds.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>

#include <cstdint>
#include <vector>

namespace godot {

class TreeSmokeNative : public RefCounted {
	GDCLASS(TreeSmokeNative, RefCounted)

	struct Fire {
		double began = 0.0;
		double left = -1.0; // its age when the game took it away, -1 while it is there
		bool used = false;
	};
	std::vector<Fire> fires_;
	std::vector<int32_t> free_;
	std::vector<int32_t> over_;
	double flames_ = 5.0, flames_out_ = 1.0, smoke_in_ = 1.0, smoke_out_ = 1.0, smoulders_ = 30.0;
	double puffs_ = 1.0; // a second and fire
	double most_ = 300.0; // a second, all together
	uint64_t seed_ = 88172645463325252ULL;

	double random();

protected:
	static void _bind_methods();

public:
	void setup(double flames, double flames_out, double smoke_in, double smoke_out, double smoulders, double puffs, double most);
	// A fire's number, until take_over() has given it back or clear().
	int add(double began);
	void set_fire(int fire, double began, double left);
	void clear();
	int count() const;

	// When its smoke begins to go, as its age. A fire taken away with its flames, or before, leaves what the prototype lets a
	// burnt patch last; one that stayed on longer smoked until it went. (Which of the two the game does isn't documented:
	// either way the wood lies under smoke.)
	double until(double left) const;
	// Puffs a second at an age.
	double rate(double age, double left) const;

	// The fires that puff in this frame of `delta` seconds. With more than most_ puffs a second between them each puffs less.
	PackedInt32Array step(double now, double delta);
	// The fires whose smoke is over since the last call: their numbers are free again.
	PackedInt32Array take_over();
};

} // namespace godot
