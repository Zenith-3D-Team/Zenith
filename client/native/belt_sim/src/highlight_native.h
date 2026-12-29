#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native geometry, mesh packing, and fluid pipeline BFS for cursor_overlay.gd,
// turret_ranges.gd, and pipeline_marks.gd.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>

#include <array>
#include <cstdint>
#include <deque>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace godot {

class HighlightNative : public RefCounted {
	GDCLASS(HighlightNative, RefCounted)

public:
	// Non-overlapping sweep-line union of Rect2 elements (cursor_overlay.gd union_rects).
	Array union_rects(const Array &p_rects) const;

	// Non-overlapping union perimeter strips of Rect2 elements (cursor_overlay.gd outline_rects).
	Array outline_rects(const Array &p_rects, float p_w) const;

	// Combined roboport logistic/construction union, subtraction, and union outlines.
	Dictionary roboport_coverage(const PackedVector2Array &p_positions, const PackedFloat32Array &p_lrs,
			const PackedFloat32Array &p_crs, bool p_edge, float p_edge_w) const;

	// Spatial-indexed BFS over roboports for logistic network component and link lines.
	Dictionary roboport_network(const PackedVector2Array &p_all_pos, const PackedFloat32Array &p_all_lr,
			const PackedFloat32Array &p_all_cr, const PackedInt32Array &p_all_units,
			int64_t p_start_unit, const Vector2 &p_start_pos, float p_start_lr, float p_start_cr,
			float p_default_cr, const PackedVector2Array &p_from_game) const;

	// Packed ArrayMesh arrays (ARRAY_VERTEX, ARRAY_COLOR) for ground-level area & cover marks.
	// Returns an empty Array when no triangles are emitted.
	Array build_area_mesh(const Array &p_area_marks, float p_lift, bool p_hills_on, float p_tile_step) const;
	// Like build_area_mesh, but when p_hills_on and p_max_quads > 0 adaptively coarsens hill subdivision
	// so large multi-roboport networks stay within ~p_max_quads quads without dropping any coverage rect.
	Array build_area_mesh_capped(const Array &p_area_marks, float p_lift, bool p_hills_on, float p_tile_step,
			int64_t p_max_quads) const;

	// Non-overlapping trapezoid row union of turret range rings: [[centre, range, min_range, turn, dir], ...].
	PackedVector2Array union_rows(const Array &p_list, float p_band_max) const;

	// Packed ArrayMesh arrays (ARRAY_VERTEX, ARRAY_COLOR) for union_rows trapezoids, subdivided on hills.
	Array build_trapezoid_mesh(const PackedVector2Array &p_quads, float p_lift, float p_step, const Color &p_color) const;

	// Packed quad mesh arrays [verts, uvs, indices] from [center, axis, ...] pairs (pipeline_marks.gd).
	Array build_pipeline_quads(const PackedVector2Array &p_centers_axes, float p_half_size, float p_lift) const;

	// Fluid pipeline BFS flood-fill + quad mesh builder (pipeline_marks.gd).
	int64_t pipeline_begin(Object *p_world, const Dictionary &p_eprops, Object *p_root,
			int64_t p_cap, bool p_show_joints, bool p_collect_lists);
	Dictionary pipeline_step(int64_t p_job_id, const Variant &p_owner_dict, const Variant &p_flood_ref,
			int64_t p_deadline_usec, int64_t p_max_step);
	Dictionary pipeline_step_capped(int64_t p_job_id, const Variant &p_owner_dict, const Variant &p_flood_ref,
			int64_t p_deadline_usec, int64_t p_max_step, bool p_strict_deadline);
	void pipeline_drop(int64_t p_job_id);
	void pipeline_clear_cache();

protected:
	static void _bind_methods();

private:
	enum PipeKind : uint8_t {
		PK_NONE = 0,
		PK_PIPE = 1,
		PK_INFINITY_PIPE = 2,
		PK_PIPE_TO_GROUND = 3,
		PK_STORAGE_TANK = 4,
	};

	struct EntityKey {
		int64_t num = 0;
		uint32_t str_hash = 0;
		bool is_num = true;
		String str;

		bool operator==(const EntityKey &p_other) const {
			if (is_num != p_other.is_num) {
				return false;
			}
			return is_num ? (num == p_other.num) : (str_hash == p_other.str_hash && str == p_other.str);
		}
	};

	struct EntityKeyHash {
		size_t operator()(const EntityKey &p_k) const {
			if (p_k.is_num) {
				uint64_t x = static_cast<uint64_t>(p_k.num);
				x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
				x = (x ^ (x >> 27)) * 0x94d049bb133111ebULL;
				return static_cast<size_t>(x ^ (x >> 31));
			}
			return static_cast<size_t>(p_k.str_hash) * 0x9e3779b97f4a7c15ULL;
		}
	};

	struct PipeEntity {
		Variant rec;
		Variant key_var;
		EntityKey key;
		int64_t unit = 0;
		int32_t proto_id = 0;
		PipeKind kind = PK_NONE;
		int32_t dir = 0;
		int32_t pc = 0;
		bool pc_mod = false;
		bool mirrored = false;
		Vector2 pos;
		int32_t tx = 0;
		int32_t ty = 0;
	};

	struct PipeChunkCache {
		int64_t inst_id = -1;
		int64_t content_rev = -1;
		bool has_tank = false;
		std::vector<PipeEntity> pipes;
		std::array<int32_t, 1024> pipe_tile;
		std::unordered_map<int64_t, int32_t> tank_tiles;
	};

	struct TankPortDef {
		float dx = 0.0f;
		float dy = 0.0f;
		int32_t way = 0;
	};

	struct PipeProtoInfo {
		PipeKind kind = PK_NONE;
		Vector2 box_min;
		Vector2 box_max;
	};

	struct WorldPipeCache {
		int64_t protos_ver = -1;
		std::unordered_map<int32_t, PipeProtoInfo> protos;
		std::unordered_map<int64_t, PipeChunkCache> chunks;
	};

	struct PipelineJob {
		Object *world = nullptr;
		uint64_t world_id = 0;
		int64_t cap = 4000;
		bool show_joints = false;
		bool collect_lists = false;
		bool finished = false;
		bool capped = false;
		int64_t nodes_count = 0;

		std::unordered_map<int32_t, int32_t> under_reach;
		std::unordered_map<int32_t, std::vector<TankPortDef>> tank_ports;

		std::deque<PipeEntity> queue;
		std::unordered_set<EntityKey, EntityKeyHash> queued;
		std::unordered_set<EntityKey, EntityKeyHash> done_keys;
		std::unordered_map<int64_t, std::pair<int64_t, int64_t>> touched_chunks;

		std::vector<Vector3> jv;
		std::vector<Vector2> juv;
		std::vector<int32_t> ji;
		std::vector<Vector3> uv3;
		std::vector<Vector2> uuv;
		std::vector<int32_t> ui;

		Array joints;
		Array unders;
	};

	std::unordered_map<uint64_t, WorldPipeCache> _world_caches;
	std::unordered_map<int64_t, PipelineJob> _jobs;
	int64_t _next_job_id = 1;

	static EntityKey _make_key(const Variant &p_key);
	void _sync_world_protos(WorldPipeCache &p_cache, Object *p_world);
	const PipeChunkCache *_ensure_chunk(WorldPipeCache &p_cache, const Dictionary &p_chunks,
			int32_t p_cx, int32_t p_cy, bool *r_rebuilt = nullptr);
	void _note_chunk(PipelineJob &p_job, const Dictionary &p_chunks, Vector2 p_at,
			Dictionary &r_new_chunks);
	const PipeEntity *_pipe_at_tile(WorldPipeCache &p_cache, const Dictionary &p_chunks,
			int32_t p_tx, int32_t p_ty, bool *r_rebuilt = nullptr);
	const PipeEntity *_at_tile(WorldPipeCache &p_cache, const Dictionary &p_chunks,
			int32_t p_tx, int32_t p_ty, bool p_tank_only, bool *r_rebuilt = nullptr);
	bool _tanks_round(WorldPipeCache &p_cache, const Dictionary &p_chunks,
			int32_t p_tx, int32_t p_ty, bool *r_rebuilt = nullptr);
	void _tank_ports_for(const PipelineJob &p_job, const PipeEntity &p_tank,
			std::vector<std::pair<Vector2i, Vector2i>> &r_ports) const;
	bool _extract_pipe_entity(const WorldPipeCache &p_cache, const Variant &p_rec_var, PipeEntity &r_out) const;
	Array _build_area_mesh_impl(const Array &p_area_marks, float p_lift, bool p_hills_on, float p_tile_step,
			int64_t p_max_quads) const;
	Dictionary _pipeline_step_impl(int64_t p_job_id, const Variant &p_owner_dict, const Variant &p_flood_ref,
			int64_t p_deadline_usec, int64_t p_max_step, bool p_strict_deadline);
};

} // namespace godot
