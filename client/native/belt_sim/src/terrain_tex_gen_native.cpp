// SPDX-License-Identifier: GPL-3.0-or-later
#include "terrain_tex_gen_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

using namespace godot;

namespace {

inline int clamp_i(int v, int lo, int hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline float clamp_f(float v, float lo, float hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline int posmod_i(int a, int b) {
	if (b <= 0) {
		return 0;
	}
	int r = a % b;
	return r < 0 ? r + b : r;
}

inline void box_blur_4f_impl(float *v, int w, int h, int r, bool rows) {
	if (w <= 0 || h <= 0 || r <= 0) {
		return;
	}
	const int lines = rows ? h : w;
	const int n = rows ? w : h;
	std::vector<float> line(static_cast<size_t>(n) * 4);
	const double inv = 1.0 / static_cast<double>(2 * r + 1);
	for (int j = 0; j < lines; j++) {
		for (int i = 0; i < n; i++) {
			const int k = (rows ? (j * w + i) : (i * w + j)) * 4;
			line[static_cast<size_t>(i) * 4 + 0] = v[k + 0];
			line[static_cast<size_t>(i) * 4 + 1] = v[k + 1];
			line[static_cast<size_t>(i) * 4 + 2] = v[k + 2];
			line[static_cast<size_t>(i) * 4 + 3] = v[k + 3];
		}
		for (int ch = 0; ch < 4; ch++) {
			double s = 0.0;
			for (int d = -r; d <= r; d++) {
				s += static_cast<double>(line[static_cast<size_t>(clamp_i(d, 0, n - 1)) * 4 + ch]);
			}
			for (int i = 0; i < n; i++) {
				const int k = (rows ? (j * w + i) : (i * w + j)) * 4;
				v[k + ch] = static_cast<float>(s * inv);
				const int add_idx = clamp_i(i + r + 1, 0, n - 1);
				const int sub_idx = clamp_i(i - r, 0, n - 1);
				s += static_cast<double>(line[static_cast<size_t>(add_idx) * 4 + ch]) -
						static_cast<double>(line[static_cast<size_t>(sub_idx) * 4 + ch]);
			}
		}
	}
}

Ref<Image> ensure_rgba8_copy(const Ref<Image> &p_img) {
	if (p_img.is_null() || p_img->is_empty()) {
		return Ref<Image>();
	}
	if (!p_img->is_compressed() && p_img->get_format() == Image::FORMAT_RGBA8 && !p_img->has_mipmaps()) {
		return p_img;
	}
	Ref<Image> copy = p_img->duplicate();
	if (copy.is_null() || copy->is_empty()) {
		return Ref<Image>();
	}
	if (copy->is_compressed()) {
		if (copy->decompress() != OK) {
			return Ref<Image>();
		}
	}
	if (copy->get_format() != Image::FORMAT_RGBA8) {
		copy->convert(Image::FORMAT_RGBA8);
	}
	return copy;
}

void blit_rgba8_raw(uint8_t *dst, int dst_w, int dst_h, const uint8_t *src, int src_w, int src_h,
		int sx, int sy, int sw, int sh, int dx, int dy) {
	if (sx < 0) {
		sw += sx;
		dx -= sx;
		sx = 0;
	}
	if (sy < 0) {
		sh += sy;
		dy -= sy;
		sy = 0;
	}
	if (dx < 0) {
		sw += dx;
		sx -= dx;
		dx = 0;
	}
	if (dy < 0) {
		sh += dy;
		sy -= dy;
		dy = 0;
	}
	sw = std::min(sw, std::min(src_w - sx, dst_w - dx));
	sh = std::min(sh, std::min(src_h - sy, dst_h - dy));
	if (sw <= 0 || sh <= 0) {
		return;
	}
	const size_t row_bytes = static_cast<size_t>(sw) * 4;
	const size_t dst_stride = static_cast<size_t>(dst_w) * 4;
	const size_t src_stride = static_cast<size_t>(src_w) * 4;
	for (int row = 0; row < sh; row++) {
		uint8_t *d = dst + static_cast<size_t>(dy + row) * dst_stride + static_cast<size_t>(dx) * 4;
		const uint8_t *s = src + static_cast<size_t>(sy + row) * src_stride + static_cast<size_t>(sx) * 4;
		if (d != s) {
			std::memmove(d, s, row_bytes);
		}
	}
}

inline uint32_t hash_2d_u32(int x, int y, uint32_t seed) {
	uint32_t h = static_cast<uint32_t>(x) * 374761393u + static_cast<uint32_t>(y) * 668265263u + seed * 1442695041u;
	h = (h ^ (h >> 13)) * 1274126177u;
	return h ^ (h >> 16);
}

inline float value_noise_2d(float fx, float fy, int period, uint32_t seed) {
	const int x0 = static_cast<int>(std::floor(fx));
	const int y0 = static_cast<int>(std::floor(fy));
	const float tx = fx - static_cast<float>(x0);
	const float ty = fy - static_cast<float>(y0);
	const float ux = tx * tx * (3.0f - 2.0f * tx);
	const float uy = ty * ty * (3.0f - 2.0f * ty);
	const int ix0 = posmod_i(x0, period);
	const int iy0 = posmod_i(y0, period);
	const int ix1 = posmod_i(x0 + 1, period);
	const int iy1 = posmod_i(y0 + 1, period);
	const float v00 = static_cast<float>(hash_2d_u32(ix0, iy0, seed) & 0xffffu) / 65535.0f;
	const float v10 = static_cast<float>(hash_2d_u32(ix1, iy0, seed) & 0xffffu) / 65535.0f;
	const float v01 = static_cast<float>(hash_2d_u32(ix0, iy1, seed) & 0xffffu) / 65535.0f;
	const float v11 = static_cast<float>(hash_2d_u32(ix1, iy1, seed) & 0xffffu) / 65535.0f;
	const float a = v00 + (v10 - v00) * ux;
	const float b = v01 + (v11 - v01) * ux;
	return a + (b - a) * uy;
}

// Unpainted local materials are eight 8-tile variants at 64 pixels per tile.
// Resolve elevations once on the loading worker, never from hazard colours.
constexpr int SLAB_SIZE = 512;
constexpr int SLAB_COUNT = SLAB_SIZE * SLAB_SIZE;
constexpr int FACE = 138; // 0.54 in the shader

// The small interlocking units have half-course offsets. Test each possible
// shared edge against its two faces: a thin dark valley separates blocks,
// broad stains do not. Keep the course straight across isolated worn pixels.
int seam_contrast(const uint8_t *src, int along, int across, int length) {
	int valley = 255 * length;
	int face = 0;
	for (int t = 1; t < length - 1; ++t) {
		const uint8_t *p = src + t * along;
		face += p[-4 * across] + p[3 * across];
	}
	for (int d = -2; d <= 1; ++d) {
		int sum = 0;
		for (int t = 1; t < length - 1; ++t) sum += src[t * along + d * across];
		valley = std::min(valley, sum);
	}
	return (face / 2 - valley) / (length - 2);
}

void interlocking_levels(const uint8_t *src, int stride, std::vector<int> &level) {
	constexpr int cols = 48, rows = 68;
	auto px = [=](int c) { return (c * SLAB_SIZE + cols / 2) / cols; };
	auto py = [=](int r) { return (r * SLAB_SIZE + rows / 2) / rows; };
	int parent[rows * cols];
	auto root = [&](int i) {
		while (parent[i] >= 0) i = parent[i];
		return i;
	};
	auto join = [&](int a, int b) {
		a = root(a);
		b = root(b);
		if (a == b || parent[a] + parent[b] < -8) return;
		if (parent[a] > parent[b]) std::swap(a, b);
		parent[a] += parent[b];
		parent[b] = a;
	};
	for (int r = 0; r < rows; ++r) {
		for (int c = 0; c < cols; ++c) {
			int i = r * cols + c;
			parent[i] = -1;
			const uint8_t *p = src + py(r) * stride + px(c) * 4 + 1;
			if (c && seam_contrast(p, stride, 4, py(r + 1) - py(r)) < 14) join(i, i - 1);
			if (r && seam_contrast(p, 4, stride, px(c + 1) - px(c)) < 14) join(i, i - cols);
		}
	}
	for (int r = 0; r < rows; ++r) {
		for (int c = 0; c < cols; ++c) {
			int id = root(r * cols + c);
			int h = FACE - 95 + (int)(hash_2d_u32(id % cols, id / cols, 721) % 191);
			for (int y = py(r); y < py(r + 1); ++y) {
				std::fill_n(&level[y * SLAB_SIZE + px(c)], px(c + 1) - px(c), h);
			}
		}
	}
}

// The larger precast panels have a regular stagger and a four-pixel tongue.
// Carry one height over the tab, including the half panels at either side.
void refined_levels(std::vector<int> &level) {
	for (int y = 0; y < SLAB_SIZE; ++y) {
		for (int x = 0; x < SLAB_SIZE; ++x) {
			int quarter = (2 * x + 1) * 20 / SLAB_SIZE;
			int row = (y + 2) / 32;
			if ((y + 2) % 32 < 4 && ((quarter + 2 * row + 1) % 4 < 2)) --row;
			int col = (quarter + 2 * (row & 1)) / 4;
			level[y * SLAB_SIZE + x] = FACE - 66 + (int)(hash_2d_u32(col, row, 257) % 133);
		}
	}
}

void bake_slab(uint8_t *dst, int stride, std::vector<int> &level, float depth) {
	// Ease to the reference plane at the variant perimeter. A different
	// randomly selected variant can touch any side, even across chunks.
	for (int i = 0; i < SLAB_COUNT; ++i) {
		int x = i % SLAB_SIZE, y = i / SLAB_SIZE;
		int margin = std::min({x, y, SLAB_SIZE - 1 - x, SLAB_SIZE - 1 - y, 5});
		level[i] = FACE + (level[i] - FACE) * margin / 5;
	}
	const float scale = depth * 64.0f / (2.0f * 255.0f * 0.75f);
	for (int i = 0; i < SLAB_COUNT; ++i) {
		int x = i % SLAB_SIZE, y = i / SLAB_SIZE;
		uint8_t *px = dst + y * stride + x * 4;
		float sx = 0, sy = 0;
		if (x && y && x < SLAB_SIZE - 1 && y < SLAB_SIZE - 1) {
			sx = (level[i - 1] - level[i + 1]) * scale;
			sy = (level[i + SLAB_SIZE] - level[i - SLAB_SIZE]) * scale;
		}
		float norm = 127.5f / std::sqrt(1.0f + sx * sx + sy * sy);
		px[0] = (uint8_t)(128 + sx * norm);
		px[1] = (uint8_t)(128 + sy * norm);
		px[2] = 0;
		px[3] = (uint8_t)level[i];
	}
}

} // namespace

Ref<Image> TerrainTexGenNative::concrete_relief(const Ref<Image> &atlas, bool refined, float depth) const {
	if (atlas.is_null() || atlas->get_width() != 4 * SLAB_SIZE || atlas->get_height() != 2 * SLAB_SIZE ||
			atlas->get_format() != Image::FORMAT_RGBA8 || !(depth > 0.0f && depth < 1.0f)) return {};
	PackedByteArray data = atlas->get_data(), out;
	int stride = atlas->get_width() * 4;
	if (out.resize(stride * atlas->get_height()) != OK) return {};
	for (int slot = 0; slot < 8; ++slot) {
		int offset = SLAB_SIZE * (slot / 4 * stride + slot % 4 * 4);
		std::vector<int> level(SLAB_COUNT);
		if (refined) refined_levels(level);
		else interlocking_levels(data.ptr() + offset, stride, level);
		bake_slab(out.ptrw() + offset, stride, level, depth);
	}
	return Image::create_from_data(atlas->get_width(), atlas->get_height(), false, Image::FORMAT_RGBA8, out);
}

PackedByteArray TerrainTexGenNative::pack_pbr_rgba8(const PackedByteArray &p_normal, const PackedByteArray &p_height,
		const PackedByteArray &p_roughness, int p_width, int p_height_px, bool p_flip_x, bool p_flip_y) const {
	PackedByteArray out;
	if (p_width <= 0 || p_height_px <= 0) {
		return out;
	}
	const int64_t total = static_cast<int64_t>(p_width) * static_cast<int64_t>(p_height_px) * 4;
	if (total <= 0) {
		return out;
	}
	const bool has_n = p_normal.size() >= total;
	const bool has_h = p_height.size() >= total;
	const bool has_r = p_roughness.size() >= total;
	if (!has_n && !has_h && !has_r) {
		return out;
	}
	out.resize(total);
	uint8_t *dst = out.ptrw();
	const uint8_t *nb = has_n ? p_normal.ptr() : nullptr;
	const uint8_t *hb = has_h ? p_height.ptr() : nullptr;
	const uint8_t *rb = has_r ? p_roughness.ptr() : nullptr;
	for (int64_t o = 0; o < total; o += 4) {
		if (has_n) {
			const uint8_t nx = nb[o];
			const uint8_t ny = nb[o + 1];
			dst[o] = p_flip_x ? static_cast<uint8_t>(255 - nx) : nx;
			dst[o + 1] = p_flip_y ? static_cast<uint8_t>(255 - ny) : ny;
		} else {
			dst[o] = 128;
			dst[o + 1] = 128;
		}
		dst[o + 2] = has_r ? rb[o] : 255;
		dst[o + 3] = has_h ? hb[o] : 128;
	}
	return out;
}

Ref<Image> TerrainTexGenNative::build_pbr_image(const Ref<Image> &p_normal, const Ref<Image> &p_height,
		const Ref<Image> &p_roughness, int p_width, int p_height_px, bool p_flip_x, bool p_flip_y,
		bool p_generate_mipmaps) const {
	if (p_width <= 0 || p_height_px <= 0) {
		return Ref<Image>();
	}
	auto extract = [&](const Ref<Image> &im) -> PackedByteArray {
		Ref<Image> rgba = ensure_rgba8_copy(im);
		if (rgba.is_null() || rgba->get_width() != p_width || rgba->get_height() != p_height_px) {
			return PackedByteArray();
		}
		return rgba->get_data();
	};
	const PackedByteArray nb = extract(p_normal);
	const PackedByteArray hb = extract(p_height);
	const PackedByteArray rb = extract(p_roughness);
	const PackedByteArray packed = pack_pbr_rgba8(nb, hb, rb, p_width, p_height_px, p_flip_x, p_flip_y);
	if (packed.is_empty()) {
		return Ref<Image>();
	}
	Ref<Image> out = Image::create_from_data(p_width, p_height_px, false, Image::FORMAT_RGBA8, packed);
	if (out.is_valid() && p_generate_mipmaps) {
		out->generate_mipmaps();
	}
	return out;
}

PackedByteArray TerrainTexGenNative::height_to_normal_rgba8(const PackedByteArray &p_height_rgba8, int p_width,
		int p_height_px, float p_strength, bool p_wrap) const {
	PackedByteArray out;
	if (p_width <= 0 || p_height_px <= 0) {
		return out;
	}
	const int64_t total = static_cast<int64_t>(p_width) * static_cast<int64_t>(p_height_px) * 4;
	if (p_height_rgba8.size() < total) {
		return out;
	}
	out.resize(total);
	const uint8_t *src = p_height_rgba8.ptr();
	uint8_t *dst = out.ptrw();
	const float strength = std::max(0.0f, p_strength);
	auto sample_h = [&](int x, int y) -> float {
		const int sx = p_wrap ? posmod_i(x, p_width) : clamp_i(x, 0, p_width - 1);
		const int sy = p_wrap ? posmod_i(y, p_height_px) : clamp_i(y, 0, p_height_px - 1);
		const size_t idx = (static_cast<size_t>(sy) * static_cast<size_t>(p_width) + static_cast<size_t>(sx)) * 4;
		return static_cast<float>(src[idx]) / 255.0f;
	};
	for (int y = 0; y < p_height_px; y++) {
		for (int x = 0; x < p_width; x++) {
			const float h00 = sample_h(x - 1, y - 1);
			const float h10 = sample_h(x, y - 1);
			const float h20 = sample_h(x + 1, y - 1);
			const float h01 = sample_h(x - 1, y);
			const float h21 = sample_h(x + 1, y);
			const float h02 = sample_h(x - 1, y + 1);
			const float h12 = sample_h(x, y + 1);
			const float h22 = sample_h(x + 1, y + 1);
			const float gx = (h20 + 2.0f * h21 + h22) - (h00 + 2.0f * h01 + h02);
			const float gy = (h02 + 2.0f * h12 + h22) - (h00 + 2.0f * h10 + h20);
			const float nx = -gx * strength;
			const float ny = -gy * strength;
			const float nz = 1.0f;
			const float len = std::max(std::sqrt(nx * nx + ny * ny + nz * nz), 1e-4f);
			const size_t o = (static_cast<size_t>(y) * static_cast<size_t>(p_width) + static_cast<size_t>(x)) * 4;
			dst[o] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(((nx / len) * 0.5f + 0.5f) * 255.0f)), 0, 255));
			dst[o + 1] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(((ny / len) * 0.5f + 0.5f) * 255.0f)), 0, 255));
			dst[o + 2] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(((nz / len) * 0.5f + 0.5f) * 255.0f)), 0, 255));
			dst[o + 3] = 255;
		}
	}
	return out;
}

PackedByteArray TerrainTexGenNative::noise_grain_rgba8(int p_size, int p_seed, float p_contrast) const {
	PackedByteArray out;
	if (p_size <= 0) {
		return out;
	}
	const int64_t total = static_cast<int64_t>(p_size) * static_cast<int64_t>(p_size) * 4;
	out.resize(total);
	uint8_t *dst = out.ptrw();
	const uint32_t seed = static_cast<uint32_t>(p_seed);
	const float contrast = clamp_f(p_contrast, 0.1f, 4.0f);
	const float inv_sz = 1.0f / static_cast<float>(std::max(p_size, 1));
	for (int y = 0; y < p_size; y++) {
		for (int x = 0; x < p_size; x++) {
			const float u = static_cast<float>(x) * inv_sz;
			const float v = static_cast<float>(y) * inv_sz;
			const float n0 = value_noise_2d(u * 4.0f, v * 4.0f, 4, seed);
			const float n1 = value_noise_2d(u * 8.0f, v * 8.0f, 8, seed + 101u);
			const float n2 = value_noise_2d(u * 16.0f, v * 16.0f, 16, seed + 202u);
			const float fbm = n0 * 0.5f + n1 * 0.3f + n2 * 0.2f;
			const float val = clamp_f((fbm - 0.5f) * contrast + 0.5f, 0.0f, 1.0f);
			const uint8_t b = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(val * 255.0f)), 0, 255));
			const size_t o = (static_cast<size_t>(y) * static_cast<size_t>(p_size) + static_cast<size_t>(x)) * 4;
			dst[o] = b;
			dst[o + 1] = b;
			dst[o + 2] = b;
			dst[o + 3] = 255;
		}
	}
	return out;
}

void TerrainTexGenNative::fill_empty_slots(const Ref<Image> &p_layer, int p_cols, int p_rows, int p_px) const {
	if (p_layer.is_null() || p_layer->is_empty() || p_cols <= 0 || p_rows <= 0 || p_px <= 0) {
		return;
	}
	if (p_layer->get_format() != Image::FORMAT_RGBA8) {
		return;
	}
	const int lw = p_cols * p_px;
	const int lh = p_rows * p_px;
	if (p_layer->get_width() != lw || p_layer->get_height() != lh) {
		return;
	}
	PackedByteArray data = p_layer->get_data();
	const int64_t expected = static_cast<int64_t>(lw) * static_cast<int64_t>(lh) * 4;
	if (data.size() < expected) {
		return;
	}
	uint8_t *buf = data.ptrw();
	const int slots = p_cols * p_rows;
	std::vector<uint8_t> filled(static_cast<size_t>(slots), 0);
	int first = -1;
	const int half = p_px / 2;
	for (int i = 0; i < slots; i++) {
		const int cx = (i % p_cols) * p_px + half;
		const int cy = (i / p_cols) * p_px + half;
		const size_t off = (static_cast<size_t>(cy) * static_cast<size_t>(lw) + static_cast<size_t>(cx)) * 4 + 3;
		if (buf[off] > 127) {
			filled[static_cast<size_t>(i)] = 1;
			if (first < 0) {
				first = i;
			}
		}
	}
	if (first < 0) {
		return;
	}
	for (int row = 0; row < p_rows; row++) {
		for (int col = 0; col < p_cols; col++) {
			const int i = row * p_cols + col;
			if (filled[static_cast<size_t>(i)] == 1) {
				continue;
			}
			int src = -1;
			for (int k = 1; k < p_cols; k++) {
				const int cand = row * p_cols + posmod_i(col - k, p_cols);
				if (filled[static_cast<size_t>(cand)] == 1) {
					src = cand;
					break;
				}
			}
			if (src < 0) {
				src = (row > 0) ? (i - p_cols) : first;
			}
			if (src >= 0 && src < slots) {
				blit_rgba8_raw(buf, lw, lh, buf, lw, lh,
						(src % p_cols) * p_px, (src / p_cols) * p_px, p_px, p_px,
						col * p_px, row * p_px);
				filled[static_cast<size_t>(i)] = 1;
			}
		}
	}
	p_layer->set_data(lw, lh, false, Image::FORMAT_RGBA8, data);
}

void TerrainTexGenNative::tile_fill_layer(const Ref<Image> &p_layer, int p_bw, int p_bh, int p_cols, int p_rows,
		int p_px) const {
	if (p_layer.is_null() || p_layer->is_empty() || p_bw <= 0 || p_bh <= 0 || p_cols <= 0 || p_rows <= 0 || p_px <= 0) {
		return;
	}
	if (p_layer->get_format() != Image::FORMAT_RGBA8) {
		return;
	}
	const int lw = p_cols * p_px;
	const int lh = p_rows * p_px;
	if (p_layer->get_width() != lw || p_layer->get_height() != lh) {
		return;
	}
	PackedByteArray data = p_layer->get_data();
	const int64_t expected = static_cast<int64_t>(lw) * static_cast<int64_t>(lh) * 4;
	if (data.size() < expected) {
		return;
	}
	uint8_t *buf = data.ptrw();
	for (int y = 0; y < lh; y += p_bh) {
		for (int x = 0; x < lw; x += p_bw) {
			if (x == 0 && y == 0) {
				continue;
			}
			const int cw = std::min(p_bw, lw - x);
			const int ch = std::min(p_bh, lh - y);
			blit_rgba8_raw(buf, lw, lh, buf, lw, lh, 0, 0, cw, ch, x, y);
		}
	}
	p_layer->set_data(lw, lh, false, Image::FORMAT_RGBA8, data);
}

void TerrainTexGenNative::clamp_template_slot_borders(const Ref<Image> &p_layer, int p_dx, int p_dy, int p_sw,
		bool p_clamp_top, bool p_clamp_bottom, bool p_clamp_right) const {
	if (p_layer.is_null() || p_layer->is_empty() || p_sw < 4 || p_layer->get_format() != Image::FORMAT_RGBA8) {
		return;
	}
	const int lw = p_layer->get_width();
	const int lh = p_layer->get_height();
	PackedByteArray data = p_layer->get_data();
	if (data.size() < static_cast<int64_t>(lw) * static_cast<int64_t>(lh) * 4) {
		return;
	}
	uint8_t *buf = data.ptrw();
	if (p_clamp_top) {
		blit_rgba8_raw(buf, lw, lh, buf, lw, lh, p_dx, p_dy + 1, p_sw, 1, p_dx, p_dy);
	}
	if (p_clamp_bottom) {
		blit_rgba8_raw(buf, lw, lh, buf, lw, lh, p_dx, p_dy + p_sw - 2, p_sw, 1, p_dx, p_dy + p_sw - 1);
	}
	if (p_clamp_right) {
		blit_rgba8_raw(buf, lw, lh, buf, lw, lh, p_dx + p_sw - 2, p_dy, 1, p_sw, p_dx + p_sw - 1, p_dy);
	}
	p_layer->set_data(lw, lh, false, Image::FORMAT_RGBA8, data);
}

void TerrainTexGenNative::blit_slots(const Ref<Image> &p_layer, const Ref<Image> &p_sheet,
		const PackedInt32Array &p_rects) const {
	if (p_layer.is_null() || p_layer->is_empty() || p_sheet.is_null() || p_sheet->is_empty()) {
		return;
	}
	if (p_layer->get_format() != Image::FORMAT_RGBA8 || p_rects.size() < 6) {
		return;
	}
	Ref<Image> sheet = ensure_rgba8_copy(p_sheet);
	if (sheet.is_null() || sheet->is_empty()) {
		return;
	}
	const int lw = p_layer->get_width();
	const int lh = p_layer->get_height();
	const int sw = sheet->get_width();
	const int sh = sheet->get_height();
	PackedByteArray dst_data = p_layer->get_data();
	const PackedByteArray src_data = sheet->get_data();
	if (dst_data.size() < static_cast<int64_t>(lw) * static_cast<int64_t>(lh) * 4 ||
			src_data.size() < static_cast<int64_t>(sw) * static_cast<int64_t>(sh) * 4) {
		return;
	}
	uint8_t *dst = dst_data.ptrw();
	const uint8_t *src = src_data.ptr();
	const int *rp = p_rects.ptr();
	const int count = p_rects.size() / 6;
	for (int i = 0; i < count; i++) {
		const int *r = rp + i * 6;
		blit_rgba8_raw(dst, lw, lh, src, sw, sh, r[0], r[1], r[2], r[3], r[4], r[5]);
	}
	p_layer->set_data(lw, lh, false, Image::FORMAT_RGBA8, dst_data);
}

void TerrainTexGenNative::tint_image_rgb(const Ref<Image> &p_img, const Color &p_tint) const {
	if (p_img.is_null() || p_img->is_empty() || p_img->get_format() != Image::FORMAT_RGBA8) {
		return;
	}
	const int w = p_img->get_width();
	const int h = p_img->get_height();
	PackedByteArray data = p_img->get_data();
	const int64_t expected = static_cast<int64_t>(w) * static_cast<int64_t>(h) * 4;
	if (data.size() < expected) {
		return;
	}
	uint8_t *buf = data.ptrw();
	const float kr = p_tint.r;
	const float kg = p_tint.g;
	const float kb = p_tint.b;
	for (int64_t i = 0; i < expected; i += 4) {
		buf[i] = static_cast<uint8_t>(std::min(255, std::max(0, static_cast<int>(static_cast<float>(buf[i]) * kr))));
		buf[i + 1] = static_cast<uint8_t>(std::min(255, std::max(0, static_cast<int>(static_cast<float>(buf[i + 1]) * kg))));
		buf[i + 2] = static_cast<uint8_t>(std::min(255, std::max(0, static_cast<int>(static_cast<float>(buf[i + 2]) * kb))));
	}
	p_img->set_data(w, h, false, Image::FORMAT_RGBA8, data);
}

void TerrainTexGenNative::swamp_layer(const Ref<Image> &p_img, const Color &p_mean, float p_lo, float p_hi) const {
	if (p_img.is_null() || p_img->is_empty() || p_img->get_format() != Image::FORMAT_RGBA8 || p_img->has_mipmaps()) {
		return;
	}
	const int w = p_img->get_width();
	const int h = p_img->get_height();
	PackedByteArray data = p_img->get_data();
	const int64_t pixels = static_cast<int64_t>(w) * static_cast<int64_t>(h);
	if (data.size() < pixels * 4) {
		return;
	}
	uint8_t *buf = data.ptrw();
	// How much each alpha lets through, of 255: never quite all, there is always some water over it.
	int show[256];
	for (int a = 0; a < 256; a++) {
		const float t = (a / 255.0f - p_lo) / std::max(p_hi - p_lo, 0.01f);
		show[a] = static_cast<int>(std::min(1.0f, std::max(0.0f, t)) * 0.9f * 255.0f + 0.5f);
	}
	int64_t covered = 0;
	int64_t sum[3] = { 0, 0, 0 };
	for (int64_t i = 0; i < pixels; i++) {
		const uint8_t *p = buf + i * 4;
		const int m = show[p[3]];
		covered += m;
		for (int c = 0; c < 3; c++) {
			sum[c] += m * p[c];
		}
	}
	const float all = static_cast<float>(pixels) * 255.0f;
	const float cover = static_cast<float>(covered) / all;
	const float mean[3] = { p_mean.r * 255.0f, p_mean.g * 255.0f, p_mean.b * 255.0f };
	// A picture so bright that it alone is over the mean is taken down until half of the light is the water's.
	float gain = 1.0f;
	float seen[3];
	for (int c = 0; c < 3; c++) {
		seen[c] = static_cast<float>(sum[c]) / all;
		if (seen[c] > 0.5f * mean[c]) {
			gain = std::min(gain, 0.5f * mean[c] / seen[c]);
		}
	}
	float water[3];
	for (int c = 0; c < 3; c++) {
		water[c] = (mean[c] - gain * seen[c]) / std::max(1.0f - cover, 0.05f);
	}
	for (int64_t i = 0; i < pixels; i++) {
		uint8_t *p = buf + i * 4;
		const float m = show[p[3]] / 255.0f;
		for (int c = 0; c < 3; c++) {
			const float v = water[c] * (1.0f - m) + gain * p[c] * m;
			p[c] = static_cast<uint8_t>(std::min(255.0f, std::max(0.0f, v + 0.5f)));
		}
		p[3] = 255;
	}
	p_img->set_data(w, h, false, Image::FORMAT_RGBA8, data);
}

double TerrainTexGenNative::mean_luma(const Ref<Image> &p_img) const {
	if (p_img.is_null() || p_img->is_empty()) {
		return 0.0;
	}
	Ref<Image> src = ensure_rgba8_copy(p_img);
	if (src.is_null() || src->is_empty()) {
		return 0.0;
	}
	const int w = src->get_width();
	const int h = src->get_height();
	if (w <= 0 || h <= 0) {
		return 0.0;
	}
	const PackedByteArray data = src->get_data();
	if (data.size() < static_cast<int64_t>(w) * static_cast<int64_t>(h) * 4) {
		return 0.0;
	}
	const uint8_t *ptr = data.ptr();
	double total = 0.0;
	const double inv_255 = 1.0 / 255.0;
	for (int j = 0; j < 64; j++) {
		const int py = clamp_i((j * h) / 64, 0, h - 1);
		for (int i = 0; i < 64; i++) {
			const int px = clamp_i((i * w) / 64, 0, w - 1);
			const size_t o = (static_cast<size_t>(py) * static_cast<size_t>(w) + static_cast<size_t>(px)) * 4;
			const double r = static_cast<double>(ptr[o]) * inv_255;
			const double g = static_cast<double>(ptr[o + 1]) * inv_255;
			const double b = static_cast<double>(ptr[o + 2]) * inv_255;
			total += 0.299 * r + 0.587 * g + 0.114 * b;
		}
	}
	return total / 4096.0;
}

PackedFloat32Array TerrainTexGenNative::box_blur_4f(const PackedFloat32Array &p_data, int p_w, int p_h,
		int p_radius, bool p_rows) const {
	PackedFloat32Array out = p_data;
	if (p_w <= 0 || p_h <= 0 || p_radius <= 0) {
		return out;
	}
	const int64_t need = static_cast<int64_t>(p_w) * static_cast<int64_t>(p_h) * 4;
	if (out.size() < need) {
		return out;
	}
	box_blur_4f_impl(out.ptrw(), p_w, p_h, p_radius, p_rows);
	return out;
}

Ref<Image> TerrainTexGenNative::build_grain_layer(const Ref<Image> &p_src, int p_x0, int p_y0, int p_w, int p_h,
		int p_size, int p_blur, float p_contrast) const {
	if (p_src.is_null() || p_src->is_empty() || p_size <= 0) {
		return Ref<Image>();
	}
	Ref<Image> src = ensure_rgba8_copy(p_src);
	if (src.is_null() || src->is_empty()) {
		return Ref<Image>();
	}
	const int sw = src->get_width();
	const int sh = src->get_height();
	const int w = std::max(p_w, 1);
	const int h = std::max(p_h, 1);
	const PackedByteArray data = src->get_data();
	if (data.size() < static_cast<int64_t>(sw) * static_cast<int64_t>(sh) * 4) {
		return Ref<Image>();
	}
	const uint8_t *sp = data.ptr();
	const size_t npx = static_cast<size_t>(w) * static_cast<size_t>(h);
	std::vector<float> lin(npx * 4, 0.0f);
	double mr = 0.0;
	double mg = 0.0;
	double mb = 0.0;
	for (int y = 0; y < h; y++) {
		const int sy = clamp_i(p_y0 + y, 0, sh - 1);
		for (int x = 0; x < w; x++) {
			const int sx = clamp_i(p_x0 + x, 0, sw - 1);
			const size_t o = (static_cast<size_t>(sy) * static_cast<size_t>(sw) + static_cast<size_t>(sx)) * 4;
			const Color c = Color(sp[o] / 255.0f, sp[o + 1] / 255.0f, sp[o + 2] / 255.0f).srgb_to_linear();
			const size_t k = (static_cast<size_t>(y) * static_cast<size_t>(w) + static_cast<size_t>(x)) * 4;
			lin[k] = c.r;
			lin[k + 1] = c.g;
			lin[k + 2] = c.b;
			mr += static_cast<double>(c.r);
			mg += static_cast<double>(c.g);
			mb += static_cast<double>(c.b);
		}
	}
	const double inv_n = 1.0 / static_cast<double>(std::max<size_t>(npx, 1));
	const float mean_r = std::max(static_cast<float>(mr * inv_n), 1e-4f);
	const float mean_g = std::max(static_cast<float>(mg * inv_n), 1e-4f);
	const float mean_b = std::max(static_cast<float>(mb * inv_n), 1e-4f);
	for (size_t t = 0; t < npx; t++) {
		lin[t * 4] = std::pow(lin[t * 4] / mean_r, p_contrast);
		lin[t * 4 + 1] = std::pow(lin[t * 4 + 1] / mean_g, p_contrast);
		lin[t * 4 + 2] = std::pow(lin[t * 4 + 2] / mean_b, p_contrast);
	}
	std::vector<float> local = lin;
	if (p_blur > 0) {
		for (int pass = 0; pass < 2; pass++) {
			box_blur_4f_impl(local.data(), w, h, p_blur, true);
			box_blur_4f_impl(local.data(), w, h, p_blur, false);
		}
	}
	const size_t out_px = static_cast<size_t>(p_size) * static_cast<size_t>(p_size);
	std::vector<float> ratio(out_px * 3, 0.0f);
	double lum = 0.0;
	for (int y = 0; y < p_size; y++) {
		int my = y % (2 * h);
		if (my >= h) {
			my = 2 * h - 1 - my;
		}
		for (int x = 0; x < p_size; x++) {
			int mx = x % (2 * w);
			if (mx >= w) {
				mx = 2 * w - 1 - mx;
			}
			const size_t k = (static_cast<size_t>(my) * static_cast<size_t>(w) + static_cast<size_t>(mx)) * 4;
			const float l = std::max(0.2126f * local[k] + 0.7152f * local[k + 1] + 0.0722f * local[k + 2], 0.05f);
			const size_t t = (static_cast<size_t>(y) * static_cast<size_t>(p_size) + static_cast<size_t>(x)) * 3;
			ratio[t] = lin[k] / l;
			ratio[t + 1] = lin[k + 1] / l;
			ratio[t + 2] = lin[k + 2] / l;
			lum += static_cast<double>(0.2126f * ratio[t] + 0.7152f * ratio[t + 1] + 0.0722f * ratio[t + 2]);
		}
	}
	const double scale = 0.5 / std::max(lum / static_cast<double>(std::max<size_t>(out_px, 1)), 1e-3);
	PackedByteArray bytes;
	bytes.resize(static_cast<int64_t>(out_px) * 4);
	uint8_t *dp = bytes.ptrw();
	for (size_t t = 0; t < out_px; t++) {
		dp[t * 4] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(static_cast<double>(ratio[t * 3]) * scale * 255.0)), 0, 255));
		dp[t * 4 + 1] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(static_cast<double>(ratio[t * 3 + 1]) * scale * 255.0)), 0, 255));
		dp[t * 4 + 2] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(static_cast<double>(ratio[t * 3 + 2]) * scale * 255.0)), 0, 255));
		dp[t * 4 + 3] = 255;
	}
	Ref<Image> im = Image::create_from_data(p_size, p_size, false, Image::FORMAT_RGBA8, bytes);
	if (im.is_valid()) {
		im->generate_mipmaps();
	}
	return im;
}

Ref<Image> TerrainTexGenNative::build_leaf_atlas(const Ref<Image> &p_src, int p_patch, int p_cells,
		const PackedInt32Array &p_centres_xy, const Vector3 &p_mean, float p_leaf_alpha, int p_blur,
		float p_edge, float p_contrast) const {
	if (p_src.is_null() || p_src->is_empty() || p_patch <= 1 || p_cells <= 0) {
		return Ref<Image>();
	}
	const int num_centres = p_centres_xy.size() / 2;
	if (num_centres <= 0) {
		return Ref<Image>();
	}
	Ref<Image> src = ensure_rgba8_copy(p_src);
	if (src.is_null() || src->is_empty()) {
		return Ref<Image>();
	}
	const int w = src->get_width();
	const int hgt = src->get_height();
	const PackedByteArray data = src->get_data();
	if (data.size() < static_cast<int64_t>(w) * static_cast<int64_t>(hgt) * 4) {
		return Ref<Image>();
	}
	const uint8_t *sp = data.ptr();
	const int *cp = p_centres_xy.ptr();
	const int r = std::max(p_patch / 2, 1);
	const float inv_r = 1.0f / static_cast<float>(r);
	const float mean_x = std::max(p_mean.x, 1e-4f);
	const float mean_y = std::max(p_mean.y, 1e-4f);
	const float mean_z = std::max(p_mean.z, 1e-4f);
	const size_t patch_px = static_cast<size_t>(p_patch) * static_cast<size_t>(p_patch);
	const int size = p_cells * p_patch;
	const size_t total_px = static_cast<size_t>(size) * static_cast<size_t>(size);
	std::vector<float> rgb(total_px * 3, 0.0f);
	std::vector<float> alpha(total_px, 0.0f);
	std::vector<float> px(patch_px * 4, 0.0f);
	std::vector<float> weighted(patch_px * 4, 0.0f);
	double lum_sum = 0.0;
	int kept = 0;
	const int cell_count = p_cells * p_cells;
	for (int i = 0; i < cell_count; i++) {
		const int ci = i % num_centres;
		const int x0 = cp[ci * 2] - r;
		const int y0 = cp[ci * 2 + 1] - r;
		for (int y = 0; y < p_patch; y++) {
			const int sy = clamp_i(y0 + y, 0, hgt - 1);
			for (int x = 0; x < p_patch; x++) {
				const int sx = clamp_i(x0 + x, 0, w - 1);
				const size_t o = (static_cast<size_t>(sy) * static_cast<size_t>(w) + static_cast<size_t>(sx)) * 4;
				const Color col = Color(sp[o] / 255.0f, sp[o + 1] / 255.0f, sp[o + 2] / 255.0f).srgb_to_linear();
				const float leaf = (static_cast<float>(sp[o + 3]) / 255.0f > p_leaf_alpha) ? 1.0f : 0.0f;
				const size_t k = (static_cast<size_t>(y) * static_cast<size_t>(p_patch) + static_cast<size_t>(x)) * 4;
				px[k] = std::pow(col.r / mean_x, p_contrast);
				px[k + 1] = std::pow(col.g / mean_y, p_contrast);
				px[k + 2] = std::pow(col.b / mean_z, p_contrast);
				px[k + 3] = leaf;
				weighted[k] = px[k] * leaf;
				weighted[k + 1] = px[k + 1] * leaf;
				weighted[k + 2] = px[k + 2] * leaf;
				weighted[k + 3] = leaf;
			}
		}
		if (p_blur > 0) {
			for (int pass = 0; pass < 2; pass++) {
				box_blur_4f_impl(weighted.data(), p_patch, p_patch, p_blur, true);
				box_blur_4f_impl(weighted.data(), p_patch, p_patch, p_blur, false);
			}
		}
		const int gx = (i % p_cells) * p_patch;
		const int gy = (i / p_cells) * p_patch;
		for (int y = 0; y < p_patch; y++) {
			const float dy = (static_cast<float>(y) + 0.5f - static_cast<float>(r)) * inv_r;
			for (int x = 0; x < p_patch; x++) {
				const size_t k = (static_cast<size_t>(y) * static_cast<size_t>(p_patch) + static_cast<size_t>(x)) * 4;
				const float cover = std::max(weighted[k + 3], 1e-3f);
				const float local = std::max((0.2126f * weighted[k] + 0.7152f * weighted[k + 1] + 0.0722f * weighted[k + 2]) / cover, 0.05f);
				const float cr = px[k] / local;
				const float cg = px[k + 1] / local;
				const float cb = px[k + 2] / local;
				const float b = clamp_f(0.2126f * cr + 0.7152f * cg + 0.0722f * cb, 0.0f, 2.0f) * 0.5f;
				const float dx = (static_cast<float>(x) + 0.5f - static_cast<float>(r)) * inv_r;
				const float edge = clamp_f((0.92f - std::sqrt(dx * dx + dy * dy) + p_edge * (b - 0.5f)) * 10.0f, 0.0f, 1.0f);
				const float a = px[k + 3] * edge;
				const size_t t = static_cast<size_t>(gy + y) * static_cast<size_t>(size) + static_cast<size_t>(gx + x);
				rgb[t * 3] = cr;
				rgb[t * 3 + 1] = cg;
				rgb[t * 3 + 2] = cb;
				alpha[t] = a;
				if (a >= 0.5f) {
					lum_sum += static_cast<double>(0.2126f * cr + 0.7152f * cg + 0.0722f * cb);
					kept += 1;
				}
			}
		}
	}
	const double scale = 0.5 / std::max(lum_sum / static_cast<double>(std::max(kept, 1)), 1e-3);
	PackedByteArray bytes;
	bytes.resize(static_cast<int64_t>(total_px) * 4);
	uint8_t *bp = bytes.ptrw();
	for (size_t t = 0; t < total_px; t++) {
		bp[t * 4] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(static_cast<double>(rgb[t * 3]) * scale * 255.0)), 0, 255));
		bp[t * 4 + 1] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(static_cast<double>(rgb[t * 3 + 1]) * scale * 255.0)), 0, 255));
		bp[t * 4 + 2] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(static_cast<double>(rgb[t * 3 + 2]) * scale * 255.0)), 0, 255));
		bp[t * 4 + 3] = static_cast<uint8_t>(clamp_i(static_cast<int>(std::round(static_cast<double>(alpha[t]) * 255.0)), 0, 255));
	}
	Ref<Image> out = Image::create_from_data(size, size, false, Image::FORMAT_RGBA8, bytes);
	if (out.is_valid()) {
		out->generate_mipmaps();
	}
	return out;
}

void TerrainTexGenNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("version"), &TerrainTexGenNative::version);
	ClassDB::bind_method(D_METHOD("concrete_relief", "atlas", "refined", "depth"), &TerrainTexGenNative::concrete_relief);
	ClassDB::bind_method(D_METHOD("pack_pbr_rgba8", "normal", "height", "roughness", "width", "height_px",
			"flip_x", "flip_y"), &TerrainTexGenNative::pack_pbr_rgba8, DEFVAL(false), DEFVAL(false));
	ClassDB::bind_method(D_METHOD("build_pbr_image", "normal", "height", "roughness", "width", "height_px",
			"flip_x", "flip_y", "generate_mipmaps"),
			&TerrainTexGenNative::build_pbr_image, DEFVAL(false), DEFVAL(false), DEFVAL(true));
	ClassDB::bind_method(D_METHOD("height_to_normal_rgba8", "height_rgba8", "width", "height_px", "strength", "wrap"),
			&TerrainTexGenNative::height_to_normal_rgba8, DEFVAL(1.0f), DEFVAL(true));
	ClassDB::bind_method(D_METHOD("noise_grain_rgba8", "size", "seed", "contrast"),
			&TerrainTexGenNative::noise_grain_rgba8, DEFVAL(1.0f));
	ClassDB::bind_method(D_METHOD("fill_empty_slots", "layer", "cols", "rows", "px"),
			&TerrainTexGenNative::fill_empty_slots, DEFVAL(32), DEFVAL(16), DEFVAL(64));
	ClassDB::bind_method(D_METHOD("tile_fill_layer", "layer", "bw", "bh", "cols", "rows", "px"),
			&TerrainTexGenNative::tile_fill_layer, DEFVAL(32), DEFVAL(16), DEFVAL(64));
	ClassDB::bind_method(D_METHOD("clamp_template_slot_borders", "layer", "dx", "dy", "sw",
			"clamp_top", "clamp_bottom", "clamp_right"),
			&TerrainTexGenNative::clamp_template_slot_borders);
	ClassDB::bind_method(D_METHOD("blit_slots", "layer", "sheet", "rects"),
			&TerrainTexGenNative::blit_slots);
	ClassDB::bind_method(D_METHOD("tint_image_rgb", "img", "tint"),
			&TerrainTexGenNative::tint_image_rgb);
	ClassDB::bind_method(D_METHOD("swamp_layer", "img", "mean", "lo", "hi"), &TerrainTexGenNative::swamp_layer);
	ClassDB::bind_method(D_METHOD("mean_luma", "img"), &TerrainTexGenNative::mean_luma);
	ClassDB::bind_method(D_METHOD("box_blur_4f", "data", "w", "h", "radius", "rows"),
			&TerrainTexGenNative::box_blur_4f);
	ClassDB::bind_method(D_METHOD("build_grain_layer", "src", "x0", "y0", "w", "h", "size", "blur", "contrast"),
			&TerrainTexGenNative::build_grain_layer, DEFVAL(4), DEFVAL(0.8f));
	ClassDB::bind_method(D_METHOD("build_leaf_atlas", "src", "patch", "cells", "centres_xy", "mean",
			"leaf_alpha", "blur", "edge", "contrast"),
			&TerrainTexGenNative::build_leaf_atlas, DEFVAL(0.85f), DEFVAL(3), DEFVAL(0.8f), DEFVAL(0.8f));
}
