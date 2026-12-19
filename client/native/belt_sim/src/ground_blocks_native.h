// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
// GroundBlocksNative: a height field's block grid for ground_height.gd (--hill-bounds, --ground-version).
// The world is cut into square blocks `block` tiles wide, lined up on 0 (32: one Factorio chunk each).
// For every block a field touches it gives the lowest and highest lift anything in the block can get
// (red and green channels, 0 where a point there may fall outside the field) and a hash of every texel the
// block's bilinear reads can touch (texels outside the field hashed as such), so two fields whose heights
// in a block are the same give the same hash there. Stateless: safe on any thread.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

class GroundBlocksNative : public RefCounted {
	GDCLASS(GroundBlocksNative, RefCounted)

protected:
	static void _bind_methods();

public:
	struct Field {
		PackedByteArray data;
		int channels = 1;
		double ox = 0.0;
		double oz = 0.0;
		double step = 1.0;
		int sx = 0;
		int sz = 0;
		bool ok = false;
	};

	int version() const { return 1; }
	// The block grid of a field: `data` its float32 texels, `channels` 1-3 a texel, `size` texels, its first
	// texel's corner at `origin`, `step` tiles a texel. Returns {"b0": Vector2i first block, "n": Vector2i
	// blocks across and down, "range": PackedFloat32Array [lo, hi] a block (row by row), "hash":
	// PackedInt64Array a block (0: no texel of the field in reach)}. Empty for an empty field.
	Dictionary build(const PackedByteArray &data, int channels, Vector2i size, Vector2 origin, double step,
			double block) const;
	// build() with the rows of blocks split over `threads` threads (0 or less: hill_threads()), the calling
	// thread one of them; the same grid bit for bit (--ground-set, ground_height.gd).
	Dictionary build_par(const PackedByteArray &data, int channels, Vector2i size, Vector2 origin, double step,
			double block, int threads) const;
	// Blocks whose hash differs between grids `a` and `b` (either may be empty: no field), as x, y pairs.
	PackedInt32Array diff(const Dictionary &a, const Dictionary &b) const;
	// Active & previous height fields for CPU bilinear sampling (ground_height.gd at/at3).
	void set_field(bool on, const PackedByteArray &data, int channels, Vector2 origin, double step, Vector2i size,
			const PackedByteArray &prev_data, int prev_channels, Vector2 prev_origin, double prev_step,
			Vector2i prev_size);
	void clear_field();
	double sample_at(double x, double z, double mix) const;
	Vector3 sample_at3(double x, double z, double mix) const;
	PackedFloat32Array sample_batch(const PackedFloat32Array &xs_zs, double mix) const;
	// --terrain-threads: the threads TerrainFieldNative.hills may use (n, `all` = up to 8 as before; default
	// the cores less 2, at least 1). `set_hill_threads(n)` overrides it (tests; -1: from the command line).
	static int hill_threads();
	void set_hill_threads(int n);
	int get_hill_threads() const { return hill_threads(); }

private:
	Field field_;
	Field prev_;
};

} // namespace godot
