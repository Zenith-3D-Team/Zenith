// FarGatherNative: far_chunks.gd fill_from_lists()'s per-instance loop in C++ (walk-stutter task 6a).
//
// A far chunk's gather starts from what its last near build kept (chunk_view.gd DrawLists: per model the
// transforms of the records drawn with it, and their moving parts). For each model the merge takes its
// transforms, and every resting part again at each transform; on the busy mock base that is 57,600 part
// instances in 86 chunks, the bulk of `w_far`'s gather on the main thread. Here the same groups are made
// in one call, as a job-pool job (job_pool.gd, FAR lane) or on the caller's thread:
//
// - set_input() on the main thread: the models as ids (main keeps the Mesh objects; none goes in here, so no
//   Resource can be let go on a job thread), per kept model its id, its transform Array (the DrawLists' own:
//   a complete DrawLists is never changed again, a rebuild makes a new one), its parts' ids and whether each
//   stands upright (Transform3D(Basis(), origin)). What the GDScript leaves out (kept types, unbakeable
//   models, lit or missing parts) main leaves out before.
// - run(): on any one thread, reads only its input. It follows fill_from_lists() and _add() exactly: a model
//   first met as a kept model shares the DrawLists' Array (shared 1) until anything is added to it, which
//   copies it first; a model first met as a part (or met again) gets its own Array; groups come out in the
//   order first added (the GDScript Dictionary's order), each with its transforms in the order added.
// - order(), groups(), shared() on the main thread after; clear() lets the input and output go (there).
// GPL-3.0, like the rest of Zenith.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>

#include <cstdint>

namespace godot {

class FarGatherNative : public RefCounted {
	GDCLASS(FarGatherNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// mesh_count: ids 0..mesh_count-1. base_ids[i]: kept model i's id; base_xf[i]: its Array of Transform3D;
	// its parts are part_ids / part_upright [part_start[i], part_start[i + 1]) (part_start has one more entry).
	void set_input(int mesh_count, const PackedInt32Array &base_ids, const Array &base_xf,
			const PackedInt32Array &part_start, const PackedInt32Array &part_ids, const PackedByteArray &part_upright);
	void run();
	// Ids in the order first added; per id there its Array of Transform3D; 1 where that Array is the input's own.
	PackedInt32Array order() const { return _order; }
	Array groups() const { return _groups; }
	PackedByteArray shared() const { return _shared; }
	// Transforms added (not counting shared ones), and run()'s time (µs).
	int64_t added() const { return _added; }
	int64_t usec() const { return _usec; }
	void clear();

private:
	int _mesh_count = 0;
	PackedInt32Array _base_ids;
	Array _base_xf;
	PackedInt32Array _part_start;
	PackedInt32Array _part_ids;
	PackedByteArray _part_upright;
	PackedInt32Array _order;
	Array _groups;
	PackedByteArray _shared;
	int64_t _added = 0;
	int64_t _usec = 0;
};

} // namespace godot
