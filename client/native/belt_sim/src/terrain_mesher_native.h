// TerrainMesherNative: chunk terrain mesh builder (scripts/world/terrain_mesher.gd +
// TileGfx.slot() from terrain_textures.gd) in C++.
// Stateless and thread-safe for JobPool workers.
// GPL-3.0, like the rest of Zenith.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>

namespace godot {

class TerrainMesherNative : public RefCounted {
	GDCLASS(TerrainMesherNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// params:
	//   coord: Vector2i
	//   tile_ids: PackedInt32Array (SIZE * SIZE = 1024)
	//   around: Array (9 PackedInt32Arrays, row-major from NW, index 4 is this chunk)
	//   colors: PackedColorArray (per tile id)
	//   kind_of: PackedByteArray (per tile id: 0 land, 1 water, 2 void)
	//   slots: PackedInt32Array (cached variant slots, or empty to compute)
	//   textured: bool
	//   coarse: bool
	//   shore_split: bool
	//   silo_holes: PackedVector3Array
	//   slot_uv: Vector2
	//   gfx_present: PackedByteArray (per tile id: 1 if TileGfx present, 0 if null)
	//   gfx_layer: PackedInt32Array
	//   gfx_priority: PackedInt32Array
	//   gfx_spills: PackedByteArray
	//   gfx_water: PackedByteArray
	//   gfx_surface: PackedFloat32Array
	//   gfx_name_hash: PackedInt64Array
	//   gfx_mat_x: PackedInt32Array
	//   gfx_mat_y: PackedInt32Array
	//   gfx_mat_count: PackedInt32Array
	//   gfx_size_start: PackedInt32Array
	//   gfx_size_count: PackedInt32Array
	//   size_s: PackedInt32Array
	//   size_prob: PackedFloat32Array
	//   size_cum_start: PackedInt32Array
	//   size_cum_count: PackedInt32Array
	//   size_cum: PackedFloat32Array
	// Returns {land: Array, shore: Array, water: Array, slots: PackedInt32Array, missing: PackedInt32Array}.
	// Surface arrays have size Mesh::ARRAY_MAX, or empty Array when the surface has no faces.
	Dictionary build(const Dictionary &params) const;
};

} // namespace godot
