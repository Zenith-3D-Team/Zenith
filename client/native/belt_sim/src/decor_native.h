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

	// list: [id, lx, ly, _] * n. Returns {ids: PackedInt32Array (first-appearance order),
	// tiles: Array of PackedInt32Array (x, y pairs per id)}.
	Dictionary place(const PackedInt32Array &p_list, int p_cx, int p_cy, const PackedInt32Array &p_mask, double p_density) const;

	// One kind's instances. cfg keys: cx, cy, upright, has_flat, lift, grass_height, grass_carpet,
	// rising (instances raised), flat_near, model_count, model_scale, model_hs, model_shift (Vector2).
	// uvs: 4 floats a variant, sizes/shifts: 2. blocks: 9 PackedInt32Array (row-major dy+1, dx+1; the
	// middle is the chunk's own mask).
	// Returns {buffer, edge_tiles (x, y pairs, tufts reaching a blocked tile), edge_floats, edge_mask,
	// rising, buckets (Array of PackedFloat32Array)}.
	Dictionary fill_group(const PackedInt32Array &p_tiles, const Dictionary &p_cfg, const PackedFloat32Array &p_uvs,
			const PackedFloat32Array &p_sizes, const PackedFloat32Array &p_shifts, const Array &p_blocks) const;

	// Port of decoratives.gd _mask_of: builds 32-row chunk bitmask and outgoing building spill boxes.
	// Returns {mask: PackedInt32Array(32), spill: PackedInt32Array}.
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

	int64_t hash2(int p_x, int p_y) const;
	int64_t hash3(int p_x, int p_y, int p_z) const;

protected:
	static void _bind_methods();
};

} // namespace godot
