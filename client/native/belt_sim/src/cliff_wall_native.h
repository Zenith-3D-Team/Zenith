// SPDX-License-Identifier: GPL-3.0-or-later
// CliffWallNative: procedural Nauvis cliff wall mesh builder for scripts/world/cliff_wall.gd.
// Stateless and thread-safe for JobPool workers.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>

namespace godot {

class CliffWallNative : public RefCounted {
	GDCLASS(CliffWallNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// Builds mesh surface arrays (size Mesh::ARRAY_MAX, or empty Array if empty) for `cells` at `level` (0..2).
	Array build_cells(const Array &cells, int level) const;
	// Builds all 3 LOD levels for a job's `cells`. Returns {arrays: Array[3], triangles: int (level 0)}.
	Dictionary build_job(const Array &cells) const;
};

} // namespace godot
