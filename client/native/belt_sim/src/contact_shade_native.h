// SPDX-License-Identifier: GPL-3.0-or-later
// ContactShadeNative: 2D SDF contact masks, foot extraction, ring joining, and MultiMesh packing
// for scripts/world/contact_shade.gd. Stateless and thread-safe for worker threads.
#pragma once

#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

class ContactShadeNative : public RefCounted {
	GDCLASS(ContactShadeNative, RefCounted)

protected:
	static void _bind_methods();

public:
	Array feet_of(const Array &groups) const;
	PackedByteArray distances(const PackedFloat32Array &w_in, int n, const Vector2 &cell, const Dictionary &cuts) const;
	Array mask_of(const Array &groups, const Array &parts, bool joins, bool belt_under) const;
	Array silo_mask_of(const Ref<ArrayMesh> &mesh, const Vector3 &hole_spec) const;
	Array silo_feet_of(const Ref<ArrayMesh> &mesh, const Vector3 &hole_spec) const;
	Array joined(const Array &rings) const;
	Array sides(const Array &rings) const;
	Dictionary prepare(const Array &rings, double patch_reach) const;
};

} // namespace godot
