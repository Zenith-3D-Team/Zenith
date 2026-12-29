// ChunkBuildNative: the per-instance loops of chunk_view.gd's ChunkPrepJob (pack_buffer, box_bounds) in C++,
// and the records' pass of a build for records whose model is already resolved (collect_rows, main thread).
// Stateless: one instance may be called from the worker threads at once.
// GPL-3.0-or-later, like the rest of Zenith.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

#include <godot_cpp/templates/hash_map.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector2.hpp>

#include <atomic>
#include <cstdint>
#include <vector>

namespace godot {

class ChunkBuildNative : public RefCounted {
	GDCLASS(ChunkBuildNative, RefCounted)

public:
	// ChunkPrepJob.pack_buffer: xforms (Transform3D), colors (Color, or empty), custom (room for zeroed
	// custom data), upright (identity basis at each origin).
	PackedFloat32Array pack_buffer(const Array &xforms, const Array &colors, bool custom, bool upright) const;
	// ChunkPrepJob.box_bounds: the merged bounds of box under each transform.
	AABB box_bounds(const AABB &box, const Array &xforms) const;
	// chunk_view.gd _walk_records' cached path for recs[from, to) (perf-rd-world task 4b, --native-collect):
	// each record whose model the record cache holds (cache_gen == generation, ...) is put in its side's
	// lists as the GDScript does; the indices of the others (and of those it can't decide) come back for
	// _walk_rec, in order. ctx = [generation, working, PipelineWarm's seen meshes, proto rows memo,
	// proto_row Callable (id -> [flags, type]), merges Callable (type, mesh -> bool)]; keep / merge = a
	// DrawPart as [by_model, recs_by_model, parts_by_model, switchable, belt_kinds, rings, belt_lo, belt_hi];
	// far = [w_off, far_xf, far_type, far_parts, far_slow].
	// --walk-shape (perf-w4-walk): with ctx[6] (shape key -> [mesh, parts, xform at the origin, is_belt, belt kind,
	// rings at the origin]), ctx[7] (base key -> variant count) and ctx[8] (an int, the hits added to it), a record
	// the record cache doesn't hold whose shape key has a template gets its row (and record cache) from it.
	PackedInt32Array collect_rows(const Array &recs, int from, int to, const Array &ctx, const Array &keep,
			const Array &merge, const Array &far) const;
	// --walk-shape: a record's shape key without its variant index (proto id, dir and the extra values that pick its
	// model), or -1 when it can't be packed exactly or has an extra key that may change its model.
	int64_t shape_base(Object *rec, bool ore = false, bool allow_cb = false, bool allow_col = false, bool walk_extras = false) const;
	// The full shape key: shape_base with the variant index `count` variants give its VARIANT_KEY seed, or -1.
	int64_t shape_key(Object *rec, int64_t count, bool ore = false, bool allow_cb = false, bool allow_col = false, bool walk_extras = false) const;
	// --tree-shape (night-perf iteration 4): a tree's transform as chunk_view.gd _model_transform makes it from its
	// `fixed` (hash) and `pos`: NatureLooks.placed with `looks` ([cum PackedFloat32Array, shapes, own pictures?]), else (null) the
	// plain yaw and size; its turn from `yaws` (chunk_view.gd yaw_table, the engine's sin/cos) when it holds 65,536 x 4.
	// `tv` (-1: not known): the picture the game drew the tree with, and its look carried in the transform (stamp).
	// collect_rows takes ctx[9] (shape key -> [mesh, parts, looks or null]) and ctx[10] (the yaw table) for trees.
	Transform3D tree_xform(const Vector2i &fixed, const Vector2 &pos, const Variant &looks, const PackedFloat32Array &yaws, int64_t tv = -1) const;
	// --native-walk-ext: 1 when this library's collect_rows takes rocks, ore tiles (plain and scattered), and the
	// records with covers or belt ends (ctx[11] the ore rocks' `scattered`, ctx[12] the pieces still to add).
	int64_t walk_ext() const;
	// --native-walk-extras: 1 when shape_base/shape_key accept allow_cb/allow_col/walk_extras and collect_rows handles
	// pipe covers and belt ends natively via ctx[17] ([dir_bases, belt_end_facing, cover_memo, cover_resolve,
	// belt_end_memo, belt_end_resolve]) and keep[9]/merge[9] (cap_parts).
	int64_t walk_extras() const;
	Vector3 stack_tip(const Array &p_surfaces) const;
	// record_scan.gd: a chunk's records (its `entities`) whose extra has `key`, in their order.
	Array records_with(const Dictionary &entities, const String &key) const;
	Array records_of(const Dictionary &entities, const PackedInt32Array &protos) const;


protected:
	static void _bind_methods();
};

// ChunkWalkNative (walk-t5, --build-walk-worker): collect_rows split in three so most of its work runs on a job thread.
// - snapshot(recs, ctx, from, to), main thread (in slices): each record read once (proto id, extra, cache_gen and cache_row, dir, covers,
//   belt ends, pos) into this store; its prototype row from the memo; the records collect_rows leaves to GDScript
//   noted; a record without a cached row that may have a shape gets a copy of its `extra` and cache_gen = SNAP_MARK
//   (-2: not cached), so a change to it after (every world.gd site that changes a record's model sets cache_gen to
//   -1) is seen at merge. ctx as collect_rows', but ctx[6] / ctx[7] copies of the shape tables nobody changes.
// - run(), a job thread (JobPoolNative): shape_row's checks, keys and template lookups on those copies, the
//   templates moved to their records' places (transform and contact rings), the record caches' rows and the
//   [rec, type] pairs made. It reads only this store (Variants copied in snapshot(): meshes, the tables' copies, the
//   cached rows' and templates' Arrays, the extra copies) and makes new Arrays; it writes no record and frees
//   nothing main shares (the store is let go on main).
// - merge(from, to, live, keep, merge, far), main thread: live = [working, PipelineWarm's seen meshes, merges
//   Callable]; the rows of records [from, to) put in the DrawPart lists exactly as collect_rows would (same order,
//   same far notes, the working state and FarChunks.merges read now), the shape hits' record caches written; the
//   slice's records for GDScript back, in order. failed() true and nothing written when one of those records
//   changed since the snapshot or its model isn't known warm: the caller walks that slice and the rest live.
class ChunkWalkNative : public RefCounted {
	GDCLASS(ChunkWalkNative, RefCounted)

public:
	static constexpr int64_t SNAP_MARK = -2;

	// [from, to): the records read by this call (from 0 starts a new walk; to -1 the rest), so a big chunk is read a
	// slice a frame. Returns the shape candidates so far.
	int snapshot(const Array &recs, const Array &ctx, int from, int to);
	void run();
	bool has_run() const;
	PackedInt32Array merge(int from, int to, const Array &live, const Array &keep, const Array &merge, const Array &far);
	bool failed() const;
	void unmark();
	// Records the store holds for C++ (cached rows and shape candidates), the shape hits among them (after run()).
	int size() const;
	int hits() const;

protected:
	static void _bind_methods();

private:
	enum Kind {
		SLOW = 0, // _walk_rec's
		CACHED = 1, // the record's cache_row
		CANDIDATE = 2, // a shape template's, if run() finds one (else SLOW)
	};
	struct Entry {
		int idx = 0;
		int kind = SLOW;
		int64_t pid = 0;
		int64_t flags = 0;
		int64_t dir = 0;
		bool bare = true;
		bool marked = false; // cache_gen set to SNAP_MARK, orig_gen the value before
		Variant orig_gen;
		int64_t expect_gen = 0;
		Variant rec;
		Variant type;
		Dictionary extra; // CANDIDATE: a copy
		Vector2 pos;
		Variant mesh;
		uint64_t mesh_id = 0;
		Variant parts;
		Transform3D x0;
		Array rings0;
		Variant is_belt_v;
		Variant kind_v;
		bool is_belt = false;
		Variant xform;
		Variant rings;
		Array crow;
		Array pair;
	};
	std::vector<Entry> _entries; // every record not skipped, in order (SLOW ones too)
	Dictionary _shapes;
	Dictionary _counts;
	int64_t _generation = 0;
	int _cands = 0;
	int _hits = 0;
	size_t _cursor = 0;
	bool _failed = false;
	HashMap<uint64_t, bool> _merges_memo;
	std::atomic<bool> _ran{ false };
};

} // namespace godot
