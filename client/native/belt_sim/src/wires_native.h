// SPDX-License-Identifier: GPL-3.0-or-later
// WiresNative: catenary wire mesh builder (scripts/world/wires.gd) and far belt lane icon/model
// worker builder + snapshot composer (scripts/world/belt_lanes.gd). Stateless and thread-safe.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

class WiresNative : public RefCounted {
	GDCLASS(WiresNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// Wires: builds a single merged 3-sided tube ArrayMesh surface array for all spans.
	// kinds[i]: 0 = copper ("w"), 1 = red ("r"), 2 = green ("g").
	Array build_wires(const PackedVector3Array &starts, const PackedVector3Array &ends, const PackedInt32Array &kinds) const;
	// The circuit connector boxes: one surface array of a small yellow box on a dark foot at each point.
	Array build_connectors(const PackedVector3Array &points) const;
	Array build_line(const PackedVector3Array &points, double radius, const Color &color) const;

	// BeltLanes Job helpers (worker-thread safe).
	PackedInt64Array belt_tiles(const Variant &l_var) const;
	PackedByteArray far_tile_mask(const Vector2i &chunk, const Variant &l_var) const;
	PackedInt32Array far_splitters(const Variant &l_var) const;
	Dictionary build_lanes(const Variant &l_var, const Variant &counts_var, double height,
			const Variant &piles_var, const Variant &steps_var, const Dictionary &curves,
			const Dictionary &variants, double lane_off, double curve_blend, double max_yaw) const;
	Array build_batch(const Array &msgs, double height, const Variant &steps_var,
			const Dictionary &curves, const Dictionary &variants, double lane_off,
			double curve_blend, double max_yaw, bool far_variants, bool proxy_lod2) const;

	// BeltLanes far-mask composer + snapshot composition (main thread).
	PackedByteArray compose_far_mask(const Dictionary &tile_masks, const Dictionary &splitters,
			const Dictionary &chunk_nodes, const Dictionary &held, const Vector3 &sq, double far_reach) const;
	Array compose_chunk(const Variant &raw_var, const Dictionary &loc) const;
	Dictionary take_snapshots(const PackedInt64Array &snap, const Dictionary &world_chunks,
			const Dictionary &raw, const Dictionary &local, const Dictionary &ask, bool snap_fast) const;
};

} // namespace godot
