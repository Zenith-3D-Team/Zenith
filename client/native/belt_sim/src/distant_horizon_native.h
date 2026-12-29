// SPDX-License-Identifier: GPL-3.0-or-later
// DistantHorizonNative: C++ hot loops for distant_horizon.gd, lod_data.gd (bake_from_world_chunk),
// behind_cull.gd, and view_priority.gd. Stateless methods are thread-safe (bake_chunk_* may run on workers).
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>

namespace godot {

class DistantHorizonNative : public RefCounted {
	GDCLASS(DistantHorizonNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// --- lod_data.gd: bake_from_world_chunk ---
	Array pack_bake_entities(const Array &ent_values) const;
	Array pack_bake_entities_dict(const Dictionary &entities) const;
	Array bake_chunk_packed(int cx, int cy, int target_res, const PackedInt32Array &tile_ids,
			const PackedInt32Array &ent_pids, const PackedVector2Array &ent_pos,
			const PackedInt32Array &ent_dirs, const PackedByteArray &proto_cat,
			const PackedByteArray &proto_prio, const PackedByteArray &proto_glow,
			const PackedByteArray &proto_hint, const PackedFloat32Array &proto_box) const;
	// The tiles of a chunk's cells with its shores kept (far_shore.h): what bake_chunk_* give, but a cell with land and
	// water is the commonest tile of the kind that shows. `around`: the 3 x 3 chunks' tiles row by row (the chunk at
	// 4), empty where not loaded; `kind_of` by tile id: 0 land, 1 water, 2 empty space. Empty for cells over 8 tiles.
	PackedInt32Array bake_tiles(int target_res, const Array &around, const PackedByteArray &kind_of) const;
	Array bake_chunk_dict(int cx, int cy, int target_res, const PackedInt32Array &tile_ids,
			const Dictionary &entities, const PackedByteArray &proto_cat,
			const PackedByteArray &proto_prio, const PackedByteArray &proto_glow,
			const PackedByteArray &proto_hint, const PackedFloat32Array &proto_box) const;

	// --- view_priority.gd ---
	PackedByteArray view_choose(const PackedFloat32Array &dists, const PackedByteArray &models,
			int cap, double slack) const;
	Array cone_planes(Object *cam_obj, const Vector2 &vp_size, double far_tiles,
			double pad_deg, double margin) const;
	Array cone_chunks(Object *cam_obj, const Vector2 &vp_size, const Array &ring_offsets,
			int cone_r, int max_subs, int collar, const Vector2 &base_yr, bool per_chunk,
			const Vector2i &g_b0, const Vector2i &g_n, const PackedFloat32Array &g_range,
			bool fading, bool p_on, const Vector2i &p_b0, const Vector2i &p_n,
			const PackedFloat32Array &p_range, const Vector2i &lead = Vector2i(0, 0)) const;
	Array ground_slab_points(Object *cam_obj, double max_far, double y_lo, double y_hi) const;
	Rect2 ground_view_rect(Object *cam_obj, double max_far, double pad, double y_lo, double y_hi) const;

	// --- behind_cull.gd ---
	PackedVector2Array cull_outline(Object *cam_obj, const Vector2i &focus_chunk, int loaded_reach,
			bool tight_cull, double y_lo, double y_hi, const Vector2 &focus_pos,
			const PackedVector2Array &shadow_outline, bool has_fpos) const;
	Vector2i cull_run_for_row(const PackedVector2Array &hull, int y, const Rect2i &square,
			bool dh_handoff, const Callable &ready_cb) const;
	Array cull_scan_rows(const PackedVector2Array &hull, const Dictionary &by_row,
			Dictionary runs, const Rect2i &square, bool full, bool dh_handoff,
			const Callable &ready_cb) const;
	Array sort_chunks_by_dist(const Array &chunks, const Vector2i &cam_chunk, bool descending) const;

	// --- distant_horizon.gd ---
	Array ring_sections(const Vector2i &center_chunk, int radius_chunks, int inner_chunks,
			const String &quality_name, const String &dropoff_name) const;
	Array sync_sections_diff(const Vector2i &center_chunk, int radius_chunks, int eff_inner,
			const String &quality_name, const String &dropoff_name, bool detail_lod_enabled,
			const Dictionary &sections, const Dictionary &populated_sections) const;
	void lod0_visibility_scan(const Dictionary &sections, const Dictionary &loaded_chunks,
			const Dictionary &mask_levels, const Array &vis_keys,
			bool vis_incremental, bool vis_full) const;
	PackedByteArray fill_mask_bytes(const Vector2i &mask_origin, int mask_size,
			const Dictionary &loaded_chunks, const Dictionary &mask_levels) const;
	Array schedule_scan(const Dictionary &sections, const Vector3 &cam_pos,
			const Array &frustum, const Dictionary &handoff_urgent) const;
	// `margin`: that many chunks more on every side (the first row and column are then theirs); the third value says
	// whether the section itself has any.
	Array gather_section_src(Dictionary mem_chunks, Object *cache, int cx0, int cy0, int side, int margin) const;
	bool section_uses(const PackedInt32Array &tiles, const PackedInt32Array &protos,
			const PackedInt32Array &tile_ids, const PackedInt32Array &ent_ids) const;
	bool runs_have(const PackedInt32Array &runs, int x) const;
	bool runs_meet(const PackedInt32Array &runs, int a, int b) const;
	PackedInt32Array runs_subtract(int x0, int x1, const PackedInt32Array &runs) const;
	PackedInt32Array normalized_runs(const PackedInt32Array &runs) const;
	Array diff_map_runs(const Dictionary &pending_rows, const Dictionary &old_rows,
			bool was_known, const Dictionary &sections) const;
	bool retiree_ready_scan(const Rect2i &rect, const Dictionary &sections) const;
	bool retiree_ready_indexed(Dictionary entry, const Dictionary &sections) const;
	Array drive_lod_sub_prepare(const Dictionary &sections, const Vector3 &cam_pos,
			const Array &frustum, int64_t now_ms, bool charted_known, bool map_old,
			const Dictionary &charted_sections, const Dictionary &charted_rows,
			Dictionary charted_sec_cache) const;
	Array collect_want_batch_impl(const Array &bucket, bool missing_only, int fixed_res, int64_t now_ms,
			bool sub_scan_old, int64_t budget_usec, Dictionary scan_resume,
			bool map_old, bool charted_known, const Dictionary &charted,
			const Dictionary &charted_rows, const Dictionary &charted_extra,
			const Dictionary &missing_chunks, const Dictionary &stale_chunks,
			Dictionary requested_chunks, Dictionary in_flight,
			Dictionary mem_chunks, Object *cache, bool cache_on, bool cache_get,
			const Dictionary &cached_region_revs, const Dictionary *loaded_chunks) const;
	Array collect_want_batch(const Array &bucket, bool missing_only, int fixed_res, int64_t now_ms,
			bool sub_scan_old, int64_t budget_usec, Dictionary scan_resume,
			bool map_old, bool charted_known, const Dictionary &charted,
			const Dictionary &charted_rows, const Dictionary &charted_extra,
			const Dictionary &missing_chunks, const Dictionary &stale_chunks,
			Dictionary requested_chunks, Dictionary in_flight,
			Dictionary mem_chunks, Object *cache, bool cache_on, bool cache_get,
			const Dictionary &cached_region_revs) const;
	Array collect_want_batch_narrow(const Array &bucket, bool missing_only, int fixed_res, int64_t now_ms,
			bool sub_scan_old, int64_t budget_usec, Dictionary scan_resume,
			bool map_old, bool charted_known, const Dictionary &charted,
			const Dictionary &charted_rows, const Dictionary &charted_extra,
			const Dictionary &missing_chunks, const Dictionary &stale_chunks,
			Dictionary requested_chunks, Dictionary in_flight,
			Dictionary mem_chunks, Object *cache, bool cache_on, bool cache_get,
			const Dictionary &cached_region_revs, const Dictionary &loaded_chunks) const;
};

} // namespace godot
