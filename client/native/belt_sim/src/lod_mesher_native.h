// LodMesherNative: the vertex/index building loops of scripts/world/lod_mesher.gd (Distant Horizon's
// section meshes: greedy terrain, coast banks, boxes, forest blocks, trees, poles) in C++.
// lod_mesher.gd's run() gives build() its inputs as one Dictionary of Packed*Arrays and scalars and
// makes the ArrayMesh from what comes back; it stays on its worker thread. build() has no state, so
// one instance per call is fine from any thread. Every step follows lod_mesher.gd, down to where it
// rounds to float32 (vertices, colours and the trees' corner offsets are float32, the rest double),
// so both paths give the same arrays (client/tests/lod_mesher_native_test.gd).
// It also holds far_chunks.gd's merge builder (merge()).
// GPL-3.0, like the rest of Zenith.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>

namespace godot {

class LodMesherNative : public RefCounted {
	GDCLASS(LodMesherNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// p: n, cell_tiles, section_origin, max_quad_tiles, detail_tier, tiles, protos, flags, tile_colors,
	// tile_kind, tile_rough, ent_top, ent_side, ent_heights, ent_metal, ent_rough, ent_cat, ent_glow, seat.
	// Returns {sv, sc, su, si, wv, wc, wi, aabb} (PackedVector3/Color/Vector2/Int32 arrays + local AABB).
	Dictionary build(const Dictionary &p) const;

	// far_chunks.gd's Merge.run(): every instance's baked model moved into place, in one pass.
	// groups: Array of [bv, bc, bi, crown_v, crown_c, crown_i, leaf_tints, kind (0 solid, 1 trees' and
	// plants', 2 low ground), xforms (Array of Transform3D), tint (Color, or null)], in Merge.run()'s order
	// (the groups' instances, then the tinted ones one group each). Returns {v, c, i, nv, nc, ni, lv, lc,
	// li, cv, cc, cu, ci}.
	Dictionary merge(const Array &groups) const;

	// Section grid sampling (replaces lod_mesher.gd sample_grid & distant_horizon.gd _sample_section_grid).
	// Returns [out_tiles, out_protos, out_flags, chunk_mask].
	// With `tile_kind` (LodPalette: 0 land, 1 water, 2 empty space, 3 lava) a cell with land and water shows the
	// commonest tile of the kind that far_shore.h gives it, so narrow land and rivers stay; without, the commonest of
	// all. `margin`: `src` starts that many chunks before the section and ends as many after it.
	Array sample_grid(int n, int sec_chunks, double cell_tiles, int level, const PackedByteArray &ent_cat,
			const Array &src, int side, const PackedByteArray &tile_kind, int margin) const;

	// Chunk cell block downsampling (replaces lod_data.gd LodChunk.downsample_to loops).
	// Returns [out_tiles, out_protos, out_flags] (empty Array on invalid arguments).
	Array downsample(const PackedInt32Array &tiles, const PackedInt32Array &protos,
			const PackedByteArray &flags, int src_res, int target_res,
			const PackedByteArray &ent_prio, const PackedByteArray &ent_cat) const;
};

} // namespace godot
