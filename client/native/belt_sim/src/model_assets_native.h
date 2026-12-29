// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
// ModelAssetsNative: pure-CPU asset and procedural mesh math for model_skin.gd,
// model_textures.gd, belt_lods.gd, belt_caps.gd, and belt_return.gd.
// Stateless across calls (safe for JobPool workers; never touches SceneTree or RenderingServer).

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector4.hpp>

#include <cstdint>

namespace godot {

class ModelAssetsNative : public RefCounted {
	GDCLASS(ModelAssetsNative, RefCounted)

	// Member String keys (avoids function-local static StringName teardown issues).
	String k_rest;
	String k_node_joints;
	String k_animated;
	String k_joints;
	String k_names;
	String k_binds;
	String k_joint_parents;
	String k_mesh_xform;
	String k_frames;
	String k_duration;
	String k_fps;
	String k_snap;
	String k_image;
	String k_moving;
	String k_bytes;
	String k_doc;
	String k_bin_at;
	String k_bin_len;
	String k_nearest;
	String k_factors;
	String k_images;
	String k_count;
	String k_arrays;
	String k_log;

protected:
	static void _bind_methods();

public:
	ModelAssetsNative();

	int version() const { return 1; }

	// --- model_skin.gd ---
	double skin_frame_rate(double p_spacing, bool p_old_anim = false) const;
	double skin_turned(const Transform3D &p_a, const Transform3D &p_b) const;
	Transform3D skin_shown(const Transform3D &p_a, const Transform3D &p_b, double p_u, double p_snap) const;
	PackedFloat32Array skin_pack(const PackedInt32Array &p_bones, const PackedFloat32Array &p_weights, int p_count) const;
	bool skin_moves(const PackedByteArray &p_moving, const PackedInt32Array &p_bones,
			const PackedFloat32Array &p_weights, int p_v) const;
	void skin_pose(Array p_arrays, const Array &p_rest) const;
	AABB skin_box_of(const Ref<Image> &p_image, int p_frames, const PackedByteArray &p_moving,
			const AABB &p_rest) const;
	double skin_peak_y(const Ref<Image> &p_image, int p_frames, int p_joints, const Array &p_groups) const;
	PackedFloat32Array skin_drill_down_frames(const Ref<Image> &p_image, int p_frames, int p_joints,
			const Array &p_groups) const;
	Dictionary skin_bake(const Dictionary &p_doc, const PackedByteArray &p_bin, bool p_old_anim = false) const;

	// --- model_textures.gd ---
	int tex_source(const Variant &p_tex) const;
	bool tex_can_wire(const Dictionary &p_doc, int p_bin_at, bool p_webp_wire = true) const;
	Dictionary tex_parse_glb(const PackedByteArray &p_bytes) const;
	/// model_check_native.h.
	Dictionary gltf_check(const Dictionary &p_doc, const PackedByteArray &p_bytes, int64_t p_bin_at, int64_t p_bin_len) const;
	Dictionary tex_extract_glb_images(const Dictionary &p_doc, const PackedByteArray &p_bytes, int p_bin_at,
			bool p_with_pictures = true) const;
	Array tex_pixel_counts(const Ref<Image> &p_img) const;
	int64_t tex_mip_bytes(int p_w, int p_h, int p_bpp) const;
	Ref<Image> tex_make_small_rgba8(const Ref<Image> &p_img, int p_size = 64) const;
	Rect2i tex_alpha_bounds_rgba8(const Ref<Image> &p_img, int p_alpha_threshold = 1) const;

	// --- belt_lods.gd ---
	Array belt_lod_build(const String &p_kind, bool p_mid, const AABB &p_box, const Array &p_surfaces,
			const Array &p_belt_rows) const;

	// --- belt_caps.gd ---
	Dictionary belt_cap_arrays(const Array &p_arrays, bool p_collect_log = false) const;

	// --- belt_return.gd ---
	Vector2 belt_return_uv_fit(const Array &p_arrays, int p_shape, bool p_runs_east = false) const;
	Vector4 belt_return_cover(const Array &p_arrays, int p_shape) const;
	Variant belt_return_build(const Array &p_arrays, int p_shape) const;
	Array belt_return_joined(const Array &p_arrays, const Array &p_ret, bool p_first = true) const;

	// --- model_library.gd, remnants ---
	// Soot on a broken model: surface -> its vertices' COLOR (what they had, darkened), which brings the whole of it, by
	// the area it shows from above, to `p_target` (linear luminance). `p_broken`: surface -> its arrays; `p_rows`: surface
	// -> its materials [[colour (linear), picture's RGBA8 bytes or none, its width, its height, share of part colours,
	// what grime leaves, tint (linear)], ...], more than one for a merged surface (CUSTOM2 the row). A piece keeps its own
	// light and dark to the power of `p_keeps`, and the soot differs by up to e^`p_spread` from one `p_cell` to the next.
	Dictionary wreck_soot(const Dictionary &p_broken, const Array &p_rows, double p_target, double p_keeps, double p_spread,
			double p_cell, int64_t p_seed) const;

	// --- mirrored_models.gd ---
	// A surface's arrays mirrored across x = 0 (Factorio's flipped buildings), its triangles wound the other way.
	Array mirror_surface(const Array &p_arrays) const;
	// A baked animation's bone matrices (3 texels a bone, a row a frame) for a model mirrored that way.
	Ref<Image> mirror_bake(const Ref<Image> &p_image) const;
};

} // namespace godot
