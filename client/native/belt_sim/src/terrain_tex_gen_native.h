// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
// TerrainTexGenNative: pure-CPU image/pixel/kernel operations for terrain_textures.gd and
// nature_looks.gd (slot compositing, empty-slot fill, tile-fill, border clamping, PBR RGBA8
// packing, Sobel height-to-normal, noise grain, luma mean, tinting, nature grain layers, and
// leaf atlas generation). Stateless and thread-safe for JobPool workers.

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

class TerrainTexGenNative : public RefCounted {
	GDCLASS(TerrainTexGenNative, RefCounted)

protected:
	static void _bind_methods();

public:
	int version() const { return 1; }

	// Terrain textures: PBR channel packing & Sobel / grain kernels
	Ref<Image> concrete_relief(const Ref<Image> &atlas, bool refined, float depth) const;
	PackedByteArray pack_pbr_rgba8(const PackedByteArray &p_normal, const PackedByteArray &p_height,
			const PackedByteArray &p_roughness, int p_width, int p_height_px, bool p_flip_x = false,
			bool p_flip_y = false) const;
	Ref<Image> build_pbr_image(const Ref<Image> &p_normal, const Ref<Image> &p_height,
			const Ref<Image> &p_roughness, int p_width, int p_height_px, bool p_flip_x = false,
			bool p_flip_y = false, bool p_generate_mipmaps = true) const;
	PackedByteArray height_to_normal_rgba8(const PackedByteArray &p_height_rgba8, int p_width, int p_height_px,
			float p_strength = 1.0f, bool p_wrap = true) const;
	PackedByteArray noise_grain_rgba8(int p_size, int p_seed, float p_contrast = 1.0f) const;

	// Terrain textures: layer compositing & pixel helpers
	void fill_empty_slots(const Ref<Image> &p_layer, int p_cols = 32, int p_rows = 16, int p_px = 64) const;
	void tile_fill_layer(const Ref<Image> &p_layer, int p_bw, int p_bh, int p_cols = 32, int p_rows = 16,
			int p_px = 64) const;
	void clamp_template_slot_borders(const Ref<Image> &p_layer, int p_dx, int p_dy, int p_sw,
			bool p_clamp_top, bool p_clamp_bottom, bool p_clamp_right) const;
	void blit_slots(const Ref<Image> &p_layer, const Ref<Image> &p_sheet, const PackedInt32Array &p_rects) const;
	void tint_image_rgb(const Ref<Image> &p_img, const Color &p_tint) const;
	double mean_luma(const Ref<Image> &p_img) const;
	// A swamp's ground under its coloured water: where the picture's alpha is over `lo` it shows through (fully
	// from `hi`), the rest is water, coloured so that the whole averages `mean`. Makes the picture opaque.
	void swamp_layer(const Ref<Image> &p_img, const Color &p_mean, float p_lo, float p_hi) const;

	// Nature looks: box blur, grain layers, and leaf spray atlas
	PackedFloat32Array box_blur_4f(const PackedFloat32Array &p_data, int p_w, int p_h, int p_radius,
			bool p_rows) const;
	Ref<Image> build_grain_layer(const Ref<Image> &p_src, int p_x0, int p_y0, int p_w, int p_h,
			int p_size, int p_blur = 4, float p_contrast = 0.8f) const;
	Ref<Image> build_leaf_atlas(const Ref<Image> &p_src, int p_patch, int p_cells,
			const PackedInt32Array &p_centres_xy, const Vector3 &p_mean, float p_leaf_alpha = 0.85f,
			int p_blur = 3, float p_edge = 0.8f, float p_contrast = 0.8f) const;
};

} // namespace godot
