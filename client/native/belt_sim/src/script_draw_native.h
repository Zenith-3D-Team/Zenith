// Mods' drawings in the world (lines, circles and rectangles; the bridge's `rdr`, docs/PROTOCOL.md): the records
// made into flat triangles a little over the ground (the shader lifts them on hills), and drawings that hang on a
// moving thing moved with it. Text is drawn by scripts/world/mod_drawings.gd.
// GPL-3.0, like the rest of Zenith.
#pragma once

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>

namespace godot {

class ScriptDrawNative : public RefCounted {
	GDCLASS(ScriptDrawNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// `records`: `rdr` records. Returns [over, ground]: each a mesh's arrays (vertex and colour, triangles), or an
	// empty Array when nothing goes there. `ground` holds those drawn on the ground (flag 2), which things hide.
	Array build(const Array &records) const;
	// Moves each of `nodes` (Node3D) by how far `units[i]` is from `bases[i]`, asking `movers.position_of(unit)`.
	void follow(Object *movers, const PackedInt64Array &units, const PackedVector3Array &bases, const Array &nodes) const;
};

} // namespace godot
