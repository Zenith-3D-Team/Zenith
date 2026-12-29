#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native twin of the per-decorative loops in scripts/world/decoratives.gd (_run_job placement/fill,
// _mask_of mask/spill building, and _cull/_cull_one/_grass_view visibility culling).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <cstdint>

namespace godot {

class DecorNative : public RefCounted {
	GDCLASS(DecorNative, RefCounted)

public:
	static constexpr int STRIDE = 16;
	static constexpr int CHUNK = 32;

	// The most pieces of one kind placed in a chunk. Factorio's own data puts at most five on a tile (5,120); a mod
	// that lays the full 255 on every tile would otherwise make 261,120 instances, 16 MB, of each kind and chunk.
	static constexpr int MAX_PIECES = 16384;
	// Numbers a piece in fill_group and place: x, y and which of its tile's pieces it is.
	static constexpr int PIECE = 3;

	// list: [id, lx, ly, amount] * n, amount the pieces of it on that tile, of which at most `pieces` are
	// taken, and fewer from the fullest tiles where a kind would pass MAX_PIECES. Returns {ids: PackedInt32Array (first-appearance order), tiles: Array of PackedInt32Array
	// (x, y, number of the piece on its tile from 0, per id)}.
	Dictionary place(const PackedInt32Array &p_list, int p_cx, int p_cy, const PackedInt32Array &p_mask, double p_density, int p_pieces) const;

	// One kind's instances. tiles: place's. cfg keys: cx, cy, upright, has_flat, lift, grass_height, grass_carpet,
	// rising (instances raised), flat_near, model_count, model_scale, model_hs, model_shift (Vector2),
	// scatter (each piece somewhere on its tile, as Factorio puts them, not in its middle) and seed (the
	// kind's, so that two kinds on one tile lie apart; 0 with scatter off), keep_off (tiles kept clear between a
	// piece's root and a blocked tile beside its own: what stands up would poke into a building; needs blocks).
	// uvs: 4 floats a variant, sizes/shifts: 2. blocks: 9 PackedInt32Array (row-major dy+1, dx+1; the
	// middle is the chunk's own mask).
	// Returns {buffer, edge_tiles (pairs: x, y of a tuft reaching a blocked tile; for a piece moved by keep_off two of
	// them, x, y and which sides are blocked, which piece it is; a neighbour chunk's change shows in them), edge_floats, edge_mask,
	// rising, buckets (Array of PackedFloat32Array)}.
	Dictionary fill_group(const PackedInt32Array &p_tiles, const Dictionary &p_cfg, const PackedFloat32Array &p_uvs,
			const PackedFloat32Array &p_sizes, const PackedFloat32Array &p_shifts, const Array &p_blocks) const;

	// Port of decoratives.gd _mask_of: builds 32-row chunk bitmask and outgoing building spill boxes.
	// Returns mask, spill, angled track proximity bytes and track_spill (x, z, prototype, facing).
	// Chunks containing angled track also return solid, the hard mask before adding track centres.
	Dictionary build_mask(int p_cx, int p_cy, const PackedInt32Array &p_tiles, const PackedByteArray &p_floors,
			const Array &p_recs, const Dictionary &p_foot, const Dictionary &p_silos,
			const PackedInt32Array &p_spill_in, bool p_rocket_vfx_enhanced) const;

	// Port of decoratives.gd _cull: updates chunk visibility, LOD visible_instance_count, and sheet dirty flags.
	// Returns {looked, culled_at, culled_distance, cull_odo, cull_next, cull_behind, vis_changed}.
	Dictionary cull_step(const Dictionary &p_chunks, Dictionary p_shares, const Dictionary &p_sheet_size,
			Dictionary p_bake_dirty, const Dictionary &p_composited, Dictionary p_cull_due,
			Dictionary p_cull_buckets, const Dictionary &p_state, Object *p_behind_cull) const;

	// Port of decoratives.gd _cull_one: culls a single chunk node and schedules its next odometer check.
	bool cull_one(const Vector2i &p_c, Object *p_node, const Vector2 &p_at, const Vector2 &p_culled_at,
			Dictionary p_shares, const Dictionary &p_sheet_size, Dictionary p_bake_dirty,
			Dictionary p_cull_due, Dictionary p_cull_buckets, double p_cull_odo,
			Object *p_behind_cull, const Dictionary &p_cfg) const;

	// Port of decoratives.gd _grass_view per-chunk distance + behind + frustum culling.
	void cull_grass(const Dictionary &p_grass, const Vector2 &p_at, double p_grass_range,
			const Array &p_planes, Object *p_behind_cull, bool p_tight_cull, const Dictionary &p_gh,
			double p_margin = 0.0) const;

	// RGBA8 pixels [from, to) with Factorio's tint (r, g, b, a; 0-1, more brightens): multiplied, or with
	// `overlay` blended over them as its `tint_as_overlay` does.
	PackedByteArray tint_pixels(const PackedByteArray &p_rgba, const PackedFloat32Array &p_tint, bool p_overlay, int p_from, int p_to) const;
	// The mean colour of what RGBA8 pixels [from, to) draw, without their black shadows, 0-1: [r, g, b as the mean of
	// the sRGB numbers, r, g, b as the mean in linear light]. They are not the same colour: a mean of sRGB numbers is
	// the darker of the two. Black where nothing is drawn.
	PackedFloat32Array look_of_pixels(const PackedByteArray &p_rgba, int p_from, int p_to) const;

	int64_t hash2(int p_x, int p_y) const;
	int64_t hash3(int p_x, int p_y, int p_z) const;

protected:
	static void _bind_methods();
};

} // namespace godot
