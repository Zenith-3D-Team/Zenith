// TerrainMesherNative: chunk terrain mesh builder (scripts/world/terrain_mesher.gd +
// TileGfx.slot() from terrain_textures.gd) in C++.
// Stateless and thread-safe for JobPool workers.
// GPL-3.0, like the rest of Zenith.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>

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
	//   shore_fill: optional bool: the coast lies in the water tiles, as Factorio's does (shaders/shore_bank.gdshaderinc,
	//     "the filled shore"): land tiles are whole, a water tile by the land gets a 4 x 4 grid of ground and one of
	//     wet shelf, CUSTOM1.x = its land neighbours + 256 (+ 512 * the paving's own ones, paving laid over natural ground
	//     there). A coarse chunk's blocks are land or water by far_shore.h. Off with
	//     shore_bank_old, without shore_split and untextured.
	//   silo_holes: PackedVector3Array
	//   slot_uv: Vector2
	//   gfx_present: PackedByteArray (per tile id: 1 if TileGfx present, 0 if null)
	//   gfx_layer: PackedInt32Array
	//   gfx_priority: PackedInt32Array
	//   gfx_spills: PackedByteArray
	//   gfx_tint: optional PackedColorArray, each tile id's tint (sRGB) for its raised border stones; white: none
	//   gfx_paving_rank: optional PackedByteArray (0 none, 1 soil, 2 stone, 3 concrete, 4 refined)
	//   border_ranks: optional PackedByteArray by tile id (border_ranks() below): raised border stones along
	//     paving's edges in `borders` (paving_border_native.h), and in CUSTOM1.y of a paved or natural tile's top
	//     4 * its higher neighbours' mask + 1024 * its own rank. Empty: neither, the ground as ever.
	//   gfx_deck_layer: optional space-platform-foundation layer, -1 disables rim fittings.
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
	// Returns {land: Array, shore: Array, water: Array, borders: Array, slots: PackedInt32Array, missing: PackedInt32Array}.
	// Surface arrays have size Mesh::ARRAY_MAX, or empty Array when the surface has no faces.
	// `borders` is in the chunk's own space (PavingBorderMesh), the others in world tiles.
	Dictionary build(const Dictionary &params) const;

	// Each tile's border rank by its name: 2 stone path, 3 concrete, 4 refined, 0 anything else.
	static PackedByteArray border_ranks(const PackedStringArray &tile_names);
	static bool any_ranked(const PackedInt32Array &tile_ids, const PackedByteArray &ranks);
	// What is among a chunk's tiles: 1 land, 2 water, 4 empty space, added up; 0: not loaded.
	static int kinds_in(const PackedInt32Array &tile_ids, const PackedByteArray &kind_of);
};

} // namespace godot
