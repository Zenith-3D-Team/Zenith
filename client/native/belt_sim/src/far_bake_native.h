#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// FarBakeNative: stateless, worker-safe C++ ports of far_chunks.gd Bake.run() (surface color bake,
// ImporterMesh simplification + remap, spatial clustering, crown puffs) and _decide/_collect loops.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>

namespace godot {

class FarBakeNative : public RefCounted {
	GDCLASS(FarBakeNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// Full Bake.run() port: returns {verts, colors, indices, coarse_verts, coarse_colors, coarse_indices,
	// crown_verts, crown_colors, crown_indices, usec}. Stateless and safe on worker threads.
	Dictionary bake(const Array &p_surfaces, const Array &p_crown_surfaces,
			double p_simplify_error, double p_cell, double p_crown_cell,
			double p_cell_coarse = 0.8, int p_min_triangles = 200) const;

	// Tree impostors (--tree-impostor-atlas): pictures of one model from `views` sides ->
	// {color, normal: RGBA8 of views * tile * tile * 4 bytes, center_y, half}, or {} with no triangles.
	Dictionary impostor(const Array &p_surfaces, const Array &p_crown_surfaces, int p_views, int p_tile) const;
	// The baker's build, for the pictures' cache key.
	String impostor_version() const;
	// The quads standing for trees in a far merge -> {v, uv, uv2, c, custom, i, rest, half}.
	Dictionary impostor_quads(const Array &p_trees) const;

	// Clusters vertices by `p_cell` and drops degenerate/duplicate triangles -> [verts, colors, indices].
	Array cluster_into(const PackedVector3Array &p_verts, const PackedColorArray &p_colors,
			const PackedInt32Array &p_indices, double p_cell) const;

	// Bakes crown_surfaces into octahedron puffs or clustered solid crown -> {crown_verts, crown_colors, crown_indices}.
	Dictionary bake_crown(const Array &p_crown_surfaces, double p_simplify_error,
			double p_cell, double p_crown_cell, int p_min_triangles = 200) const;

	// Single-pass annulus row-run diff over world.chunks_by_row() for up to 6 concentric circles.
	// Returns {runs: Dictionary, todo: Array[Vector2i], queued: Dictionary}.
	Dictionary diff_annulus_runs(const Dictionary &p_rows, const Dictionary &p_prev_runs,
			const Vector3 &p_at, const Vector2 &p_focus,
			double p_from, double p_full, double p_coarse_from, double p_coarse_full,
			double p_near_focus, double p_near_slack,
			bool p_far_coarse, bool p_close_merge, bool p_collect,
			const Dictionary &p_world_chunks, const Array &p_added) const;

	// Evaluates visibility/coarse hysteresis over p_todo[p_pass_next .. p_stop) with optional usec deadline.
	// Returns {next: int, far_add: int, transitions: Array[[cv, state, mode, want_coarse, coord]]}.
	Dictionary decide_slice(const Array &p_todo, int p_pass_next, int p_stop,
			const Dictionary &p_world_chunks,
			const Vector3 &p_at, const Vector2 &p_focus,
			const PackedVector3Array &p_points, const PackedVector2Array &p_looks,
			const Dictionary &p_cfg, int64_t p_until_usec) const;

	// Sorts [cv, serial] entries by (uncovered first, squared chunk distance to p_focus).
	Array sort_far_priority(const Array &p_entries, const Vector2 &p_focus) const;
};

} // namespace godot
