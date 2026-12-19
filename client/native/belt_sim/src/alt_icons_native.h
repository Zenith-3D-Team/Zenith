#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native twin of the card path's sort, pack and join in scripts/ui/factorio/alt_overlay.gd (_gpu_fill,
// _gpu_sort_chunks, _gpu_join): each chunk's Alt-mode icon instances held here, sorted farthest first along
// the view and packed 16 floats an instance, the chunks joined farthest first. Same keys, ties and layout as
// the GDScript, which stays the fallback (--alt-native=off).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace godot {

class AltIconsNative : public RefCounted {
	GDCLASS(AltIconsNative, RefCounted)

public:
	static constexpr int FLOATS = 16;

	// One chunk's icons: per entity anchors, refs, cell_start, cell_count, skip (1 = hover-only, not on the
	// card); per cell offset, side, pic (layer + 4096 * (mark layer + 1)). Returns whether anything differs
	// from what this chunk held.
	bool set_chunk(Vector2i p_c, const PackedVector3Array &p_anchors, const PackedFloat32Array &p_refs,
			const PackedInt32Array &p_cell_start, const PackedInt32Array &p_cell_count, const PackedByteArray &p_skip,
			const PackedVector2Array &p_cell_offset, const PackedFloat32Array &p_cell_side,
			const PackedFloat32Array &p_cell_pic);
	// Joins 0..4 non-empty cache tuples [anchors, refs, starts, counts, skip, offs, sides, pics] in C++.
	// Returns 1 if changed/added, 0 if unchanged, -1 if erased because empty.
	int set_chunk_caches(Vector2i p_c, const Array &p_caches, bool p_erase_if_empty = true);
	// 64-bit FNV-1a raw-byte hash of a single ChunkCache's packed arrays.
	int64_t hash_chunk_cache(const PackedVector3Array &p_anchors, const PackedFloat32Array &p_refs,
			const PackedInt32Array &p_cell_start, const PackedInt32Array &p_cell_count, const PackedByteArray &p_skip,
			const PackedVector2Array &p_cell_offset, const PackedFloat32Array &p_cell_side,
			const PackedFloat32Array &p_cell_pic) const;
	// Packs [tex_layer + 4096 * (mark_layer + 1)] floats in C++.
	PackedFloat32Array pack_pics(const PackedInt32Array &p_tex_layers, const PackedInt32Array &p_mark_layers) const;
	// AltOverlay.grid(n) / sequence_cells(n, row) packed as [x, y, side, ...].
	PackedFloat32Array grid_layout(int p_n) const;
	PackedFloat32Array sequence_layout(int p_n, double p_sx, double p_sy, double p_scale, int p_per_row,
			int p_rows_max, double p_sep, double p_lift) const;

	bool erase_chunk(Vector2i p_c);
	bool has_chunk(Vector2i p_c) const;
	void clear();
	int chunk_count() const;
	// Instances in the last build().
	int instance_count() const;
	// Every chunk's instances, farthest chunk first, each chunk's farthest first.
	PackedFloat32Array build(Vector3 p_fwd);
	// One chunk's sorted block for `fwd` (tests).
	PackedFloat32Array chunk_data(Vector2i p_c, Vector3 p_fwd);

	// Moving wagon / robot cargo GPU icon buffer packing (same 16-float format, sorted farthest first).
	PackedFloat32Array pack_mover_icons(Vector3 p_fwd, const PackedVector3Array &p_anchors,
			const PackedFloat32Array &p_refs, const PackedInt32Array &p_cell_start,
			const PackedInt32Array &p_cell_count, const PackedVector2Array &p_cell_offset,
			const PackedFloat32Array &p_cell_side, const PackedFloat32Array &p_cell_pic,
			bool p_apply_field = false, double p_mix = 1.0) const;

	// --alt-relift: the ground's height field as ground_height.gd's sample_state() gives it (once a version()).
	void set_field(const Array &p_state);
	// Each anchor's y set to its flat height plus the ground under its x, z: GroundHeight.at's sum in doubles,
	// the same steps in the same order (ground_height.gd's at and _at_in), `mix` its fade's mix now.
	PackedVector3Array lift(const PackedVector3Array &p_anchors, const PackedFloat64Array &p_flat, double p_mix) const;

	// AltArrows MultiMesh chunk buffer store & packing (12 floats per Transform3D).
	void arrows_clear();
	bool arrows_erase_chunk(Vector2i p_c);
	void arrows_set_chunk(Vector2i p_c, int64_t p_ver, const Array &p_kinds_xforms, const Dictionary &p_fluid_xforms);
	Array arrows_build_kind(int p_kind, const PackedInt32Array &p_chunks_xy, int p_alloc_cap);
	Dictionary arrows_build_fluids(const PackedInt32Array &p_chunks_xy, const Dictionary &p_fluid_caps);
	PackedFloat32Array pack_xforms_3d(const Array &p_xforms, int p_alloc_cap) const;

	// QualityMarks MultiMesh buffer packing (12 floats per Vector3 point at uniform scale).
	PackedFloat32Array pack_points_mm(const PackedVector3Array &p_points, double p_scale, int p_alloc_cap) const;
	PackedFloat32Array pack_points_arr_mm(const Array &p_points, double p_scale, int p_alloc_cap) const;
	PackedFloat32Array join_points_mm(const Array &p_chunks_points, double p_scale, int p_alloc_cap) const;

protected:
	static void _bind_methods();

private:
	struct Chunk {
		int x = 0;
		int y = 0;
		uint64_t desc_hash = 0;
		PackedVector3Array anchors;
		PackedFloat32Array refs;
		PackedInt32Array cell_start;
		PackedInt32Array cell_count;
		PackedByteArray skip;
		PackedVector2Array cell_offset;
		PackedFloat32Array cell_side;
		PackedFloat32Array cell_pic;
		std::vector<float> block;
		bool block_ok = false;
		float bfx = 0.0f, bfy = 0.0f, bfz = 0.0f;
	};

	struct ArrowChunk {
		int x = 0;
		int y = 0;
		int64_t ver = 0;
		std::vector<float> kinds[3];
		std::unordered_map<std::string, std::vector<float>> fluids;
	};

	struct Field {
		PackedByteArray data;
		int64_t channels = 1;
		double ox = 0.0, oz = 0.0, step = 1.0;
		int64_t sx = 0, sz = 0;
		bool ok = false;
	};
	static double at_in(const Field &p_f, double p_x, double p_z);
	Field field;
	Field prev;
	bool field_on = false;

	static int64_t key_of(int p_x, int p_y) { return ((int64_t)p_x << 32) | (int64_t)(uint32_t)p_y; }
	void fill(Chunk &p_ch, const Vector3 &p_fwd);

	std::unordered_map<int64_t, Chunk> chunks;
	std::vector<int64_t> sort_keys;
	std::vector<int32_t> inst_ent;
	std::vector<int32_t> inst_cell;
	int last_count = 0;

	std::unordered_map<int64_t, ArrowChunk> arrow_chunks;
	uint64_t last_arrow_sig[3] = { 0, 0, 0 };
	bool last_arrow_valid[3] = { false, false, false };
	std::unordered_map<std::string, uint64_t> last_fluid_sig;
};

} // namespace godot
