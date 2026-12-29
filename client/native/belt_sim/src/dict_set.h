#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Putting a Dictionary where one is already. godot-cpp 4.5's `Dictionary::operator=(Dictionary &&)` writes over the
// old handle without letting go of it, an empty one too, so `a = Dictionary()`, `a = made()` and `a = variant` leak on
// every call (what a held is never freed). Starting one (`Dictionary a = made();`) and copying from a named one
// (`a = b;`) are fine, as are Array, String, Variant and the packed arrays, which swap. A sort of Dictionaries, or of
// structs with one in them, leaks too: hold it as a Variant there.
// tools/native_portability_check.py finds such lines.

#include <godot_cpp/variant/dictionary.hpp>

namespace godot {

inline void set_dict(Dictionary &r_to, const Dictionary &p_from) {
	r_to = p_from;
}

} // namespace godot
