// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/string.hpp>

#include <cstdint>

namespace zenith {

/// {"problem": what is wrong with a model's file, "" for a sound one}, with "doc" for a sound one better read as
/// that: the reader copies a whole buffer view for every list in it, so when many share large ones each list is given
/// a view of its own there, and the parts of clips that change what Zenith doesn't show are left out. Asked before Godot's glTF reader gets it, which takes
/// the file's own word for its sizes, numbers and what belongs to what. `doc` is the model's JSON, `bytes` the
/// file, its binary chunk at `bin_at` (-1: none) and `bin_len` long. Reads only; any thread.
godot::Dictionary gltf_check(const godot::Dictionary &doc, const godot::PackedByteArray &bytes, int64_t bin_at, int64_t bin_len);

} // namespace zenith
