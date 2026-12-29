#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native helpers for mod_files.gd, mod_graphics.gd, and sprite_standins.gd:
// - Zip central directory indexing & entry decompression, directory listing, Factorio path splitting, version compare.
// - Bridge graphics manifest merging & Lua prototype/graphics path normalization/merging.
// - Sprite standin layer planning, RGBA8 byte tinting, quad/UV mesh packing, and MultiMesh instance packing.
// Methods are thread-safe (const / no shared mutable state) so worker threads can call them concurrently.

#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

class ModFilesNative : public RefCounted {
	GDCLASS(ModFilesNative, RefCounted)

private:
	StringName sn_icons;
	StringName sn_tiles;
	StringName sn_decor;
	StringName sn_ents;
	StringName sn_sprites;
	StringName sn_looks;

	StringName sn_n;
	StringName sn_e;
	StringName sn_s;
	StringName sn_w;
	StringName sn_kn;
	StringName sn_ke;
	StringName sn_ks;
	StringName sn_kw;

	StringName sn_q;
	StringName sn_f;
	StringName sn_m;
	StringName sn_o;
	StringName sn_l;
	StringName sn_fs;
	StringName sn_p;
	StringName sn_st;
	StringName sn_x;
	StringName sn_y;

	StringName sn_px;
	StringName sn_lo;
	StringName sn_hi;
	StringName sn_size;
	StringName sn_placed;
	StringName sn_center_offset;
	StringName sn_uv_rect;

protected:
	static void _bind_methods();

public:
	ModFilesNative();

	// --- mod_files.gd: zip & directory manifest indexing ---
	PackedStringArray split_path(const String &p_path) const;
	Dictionary zip_index(const String &p_path) const;
	String find_zip_info_root(const Dictionary &p_files) const;
	PackedByteArray zip_read_entry(const Ref<FileAccess> &p_file, const PackedInt64Array &p_entry) const;
	PackedStringArray files_in_zip(const Dictionary &p_files, const String &p_mod,
			const String &p_root, const String &p_dir) const;
	PackedStringArray index_directory(const String &p_dir, bool p_recursive = false) const;
	int compare_versions(const String &p_a, const String &p_b) const;
	bool newer_version(const String &p_a, const String &p_b) const;

	// --- mod_graphics.gd: Lua prototype / graphics path merging ---
	String normalize_mod_path(const String &p_path) const;
	Dictionary merge_graphics_parts(const Array &p_parts) const;
	Dictionary merge_prototype_paths(const Dictionary &p_base, const Dictionary &p_override,
			bool p_overwrite = true) const;

	// --- sprite_standins.gd: layer planning, pixel tinting, quad/UV & MultiMesh packing ---
	PackedByteArray tint_rgba_bytes(const PackedByteArray &p_data, const Color &p_tint) const;
	bool tint_image(const Ref<Image> &p_img, const Color &p_tint) const;
	double compute_density(const Array &p_layers, double p_base_px = 64.0, double p_max_density = 128.0) const;
	String dir_key(const Dictionary &p_rec, int p_direction) const;
	Array frame_src(const Array &p_layer, const Dictionary &p_anim, int p_g) const;
	Dictionary plan_standin_layers(const Array &p_layers, const Array &p_work, bool p_with_anim,
			double p_max_px = 2048.0, double p_base_px = 64.0, double p_max_density = 128.0) const;
	Dictionary pack_quad_spec(int p_width, int p_height, const Vector2 &p_centre, double p_px,
			double p_pitch_deg = 48.0) const;
	Array pack_quad_uv_arrays(const Vector2 &p_size, const Vector3 &p_center_offset,
			const Rect2 &p_uv_rect = Rect2(0.0f, 0.0f, 1.0f, 1.0f)) const;
	PackedFloat32Array pack_standin_instances(const PackedVector2Array &p_positions,
			const PackedFloat32Array &p_lifts, const PackedByteArray &p_running,
			double p_pitch_deg = 48.0) const;
};

} // namespace godot
