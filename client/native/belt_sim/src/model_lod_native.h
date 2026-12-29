#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// ModelLodNative: pure-CPU worker mesh geometry steps from scripts/world/model_lods.gd.
// Stateless and const: safe to call concurrently from JobPool worker threads.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/variant.hpp>

namespace godot {

class ModelLodNative : public RefCounted {
	GDCLASS(ModelLodNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// Welds surface vertex positions on a 1/1024-tile grid (optionally separated by material row).
	// surfaces: Array of [verts: PackedVector3Array, normals, idx: PackedInt32Array or null, ...].
	// Returns [verts: PackedVector3Array, idx: PackedInt32Array, remap: PackedInt32Array].
	Array weld_positions(const Array &p_surfaces, const Variant &p_rows = Variant()) const;

	// +1 when (b - a) x (c - a) aligns with vertex normals, -1 when against (Godot clockwise front faces).
	double winding(const PackedVector3Array &p_verts, const Variant &p_normals, const Variant &p_idx) const;

	// Area-weighted smooth vertex normals over welded vertices.
	PackedVector3Array smooth_normals(const PackedVector3Array &p_verts, const PackedInt32Array &p_idx, double p_sign = -1.0) const;

	// Maps simplified welded LOD indices back to original vertices with best-fitting normal.
	PackedInt32Array remap_simplified_vertices(const PackedVector3Array &p_verts, const Variant &p_src_normals,
			const PackedInt32Array &p_remap, const PackedInt32Array &p_lod, double p_sign) const;

	// Union-find connected part analysis on welded geometry: {part_of, boxes, whole}.
	Dictionary analyze_parts(const PackedVector3Array &p_verts, const PackedInt32Array &p_idx) const;

	// Checks whether `p_lod` preserves silhouette bounds and all connected parts above KEEP_PARTS * error.
	// If `p_remap` is non-empty, LOD indices are remapped through `p_remap` into welded vertices.
	bool parts_kept_by(const PackedVector3Array &p_verts, const PackedInt32Array &p_part_of, const Array &p_boxes,
			const AABB &p_whole, const PackedInt32Array &p_lod, double p_error,
			const PackedInt32Array &p_remap = PackedInt32Array()) const;

	// Thins swept tubes (a tree's trunk, branches and twigs) in welded geometry: fewer sides, rings left
	// out, and an end thinner than `p_error` drawn to a point, with no vertex of the tube further than
	// `p_error` tiles from what is left. No tube is dropped or shortened by more than that. Parts that are
	// no such tube keep their triangles. Returns indices into `p_verts`.
	PackedInt32Array simplify_tubes(const PackedVector3Array &p_verts, const PackedInt32Array &p_idx, double p_error) const;

	// Coplanar overlap check across surfaces: [total_area, on_surfaces_dict, covered_tris_dict].
	Array fights(const Array &p_surfaces, const Array &p_indices) const;

	// Drops triangles lying wholly underneath a same-facing coplanar triangle.
	Array without_covered(const Array &p_surfaces, const Array &p_indices) const;

	// Total triangle surface area across surfaces.
	double surface_area(const Array &p_surfaces, const Array &p_indices) const;

	// Compacts a surface's vertex attribute arrays to only vertices referenced by `p_idx`.
	Array compact_surface(const Array &p_arrays, const PackedInt32Array &p_idx) const;

	// Solid clustered octahedron shadow hull for tree crowns: {v: PackedVector3Array, uv: PackedVector2Array}.
	Dictionary build_crown_hull(const Array &p_crown_surfaces) const;

	// Legacy card/core shadow stand-in geometry for tree crowns: {v: PackedVector3Array, uv: PackedVector2Array}.
	Dictionary build_crown_arrays(const Array &p_arrays, bool p_all_core, bool p_decimate_cards, bool p_quad_shadows) const;

	// Extracts and spatially sorts leaf cards from a crown surface: {centers, starts, tris, non_card}.
	Dictionary parse_tree_cards(const Array &p_arrays, const PackedInt32Array &p_index) const;

	// Selects every `p_step`-th card (at least `p_min_cards` when available).
	PackedInt32Array pick_tree_cards(int p_card_count, int p_step, int p_min_cards) const;

	// Builds a scaled leaf-card + simplified core surface array (Mesh.ARRAY_MAX).
	Array build_tree_card_surface(const Array &p_arrays, const PackedVector3Array &p_centers,
			const PackedInt32Array &p_starts, const PackedInt32Array &p_tris,
			const PackedInt32Array &p_kept, double p_scale, const PackedInt32Array &p_core_idx) const;
};

} // namespace godot
