#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// CreatureMeshSliceNative: pure-CPU mesh slicer from scripts/addons/addon_creatures.gd.
// Stateless and const: safe to call concurrently from WorkerThreadPool tasks (precut).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

class CreatureMeshSliceNative : public RefCounted {
	GDCLASS(CreatureMeshSliceNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// Extracts a single limb plan from `surfaces` ([{s, fmt, src}, ...]); returns null if empty.
	Variant leg_plan(const Array &p_surfaces, int p_limb_idx) const;

	// Extracts a body-part plan (0=head, 1=thorax, 2=abdomen) and closed inner-meat cross-section
	// cap from `surfaces`; returns null if empty.
	Variant part_plan(const Array &p_surfaces, int p_target_part, double p_scale, bool p_is_worm) const;

	// Slices picked triangle vertex attributes for each entry in `per_surface` centred at `p_centroid`.
	Array sliced_arrays(const Array &p_per_surface, const Vector3 &p_centroid) const;
};

} // namespace godot
