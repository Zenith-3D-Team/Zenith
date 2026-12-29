// TerrainMesherNative: see terrain_mesher_native.h. Read scripts/world/terrain_mesher.gd and
// scripts/world/terrain_textures.gd (TileGfx) beside this.
// GPL-3.0, like the rest of Zenith.
#include "terrain_mesher_native.h"

#include "far_shore.h"
#include "paving_border_native.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>
#include <godot_cpp/variant/vector4.hpp>
#include <godot_cpp/variant/vector4i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <unordered_set>
#include <vector>

using namespace godot;

namespace {

constexpr int SIZE = 32;
constexpr int PADDED = SIZE + 2;
constexpr int COARSE = 4;
constexpr int SHORE_SUBDIV = 4;

constexpr float WATER_Y = -0.2f;
constexpr float BANK_BOTTOM = -0.45f;
constexpr float SHELF_Y = WATER_Y + 0.01f;
constexpr float SHELF_INLAND_Y = -0.004f;
constexpr float SHELF_UNDER_LAND = 1.0f;
constexpr float SHELF_OVER_WATER = 2.0f;
constexpr float DECK_BOTTOM = -0.6f;

constexpr uint8_t LAND = 0;
constexpr uint8_t WATER = 1;
constexpr uint8_t UNKNOWN = 2;
constexpr uint8_t VOID_KIND = 3;

constexpr int COLS = 32;
constexpr int ROW_4 = 0;
constexpr int ROW_2 = 8;
constexpr int ROW_1 = 10;
constexpr float NATURAL_CODE = 95.05f;

constexpr int OFFSETS[8] = {
	1, -1, PADDED, -PADDED,
	PADDED + 1, PADDED - 1, 1 - PADDED, -1 - PADDED
};
constexpr int SIDE_DX[4] = { 1, -1, 0, 0 };
constexpr int SIDE_DY[4] = { 0, 0, 1, -1 };

// On CUSTOM1.x of a coast quad: it lies on a water tile and the mask names its land neighbours
// (terrain_common.gdshaderinc SHORE_FILL).
constexpr int SHORE_FILL = 256;
// How far shaders/shore_bank.gdshaderinc's shore_wander goes either way, and its `rim`.
constexpr float SHORE_WANDER_MOST = 0.25f;
constexpr float SHORE_RIM = 0.14f;
// On the same: from this bit on the mask of the paving's own neighbours, for paving laid over natural ground there.
constexpr int SHORE_PART = 9;

// shore_line in shaders/shore_bank.gdshaderinc: how far a place in a water tile is past the shore, tiles.
// Only at the tile's quarters here (`qx`, `qz` 0 to 4), where the mesh has its corners.
float shore_line(int land, int qx, int qz) {
	static constexpr float NARROW = 0.4f;
	const bool e = land & 1, w = land & 2, s = land & 4, n = land & 8;
	const bool se = e || s || (land & 16), sw = w || s || (land & 32);
	const bool ne = e || n || (land & 64), nw = w || n || (land & 128);
	const bool side = e || w || s || n;
	const bool lone = (se && !e && !s) || (sw && !w && !s) || (ne && !e && !n) || (nw && !w && !n);
	const auto corner = [](bool land_there) { return land_there ? -0.5f : 0.5f; };
	const auto edge = [](bool land_there, bool a, bool b) {
		return land_there ? -0.5f : (a && b ? NARROW : (a || b ? 0.0f : 0.5f));
	};
	float middle = side ? 0.0f : 0.5f;
	if ((e || w) && (s || n)) {
		middle = -0.5f;
	}
	if ((side && lone) || (e && w) || (s && n)) {
		middle = NARROW;
	}
	if (e && w && s && n) {
		middle = 0.5f;
	}
	const float at[3][3] = {
		{ corner(nw), edge(n, nw, ne), corner(ne) },
		{ edge(w, nw, sw), middle, edge(e, ne, se) },
		{ corner(sw), edge(s, sw, se), corner(se) },
	};
	const int x = qx < 2 ? 0 : 1, z = qz < 2 ? 0 : 1;
	const float fx = 0.5f * (float)qx - (float)x, fz = 0.5f * (float)qz - (float)z;
	const float a = at[z][x] + (at[z][x + 1] - at[z][x]) * fx;
	const float b = at[z + 1][x] + (at[z + 1][x + 1] - at[z + 1][x]) * fx;
	return a + (b - a) * fz;
}

inline float clampf_(float v, float lo, float hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline int posmod_size(int v) {
	int r = v % SIZE;
	return r < 0 ? r + SIZE : r;
}

template <typename T, typename PackedT>
void copy_to_packed(const std::vector<T> &src, PackedT &dst) {
	dst.resize((int64_t)src.size());
	if (!src.empty()) {
		std::memcpy(dst.ptrw(), src.data(), src.size() * sizeof(T));
	}
}

struct SurfaceBuf {
	std::vector<Vector3> verts;
	std::vector<Vector3> normals;
	std::vector<Color> colors;
	std::vector<Vector2> uvs;
	std::vector<Vector2> origins;
	std::vector<float> custom0;
	std::vector<float> custom1;
	std::vector<int32_t> indices;

	void reserve_quads(size_t n_quads) {
		verts.reserve(n_quads * 4);
		normals.reserve(n_quads * 4);
		colors.reserve(n_quads * 4);
		uvs.reserve(n_quads * 4);
		origins.reserve(n_quads * 4);
		custom0.reserve(n_quads * 16);
		custom1.reserve(n_quads * 16);
		indices.reserve(n_quads * 6);
	}

	void quad(const Vector3 &a, const Vector3 &b, const Vector3 &c, const Vector3 &d,
			const Vector3 &normal, const Color &ca, const Color &cb, const Color &cc, const Color &cd,
			const Rect2 &uv, const Color &c0, const Color &c1, const Vector4 &shares) {
		if (verts.empty() && verts.capacity() == 0) {
			reserve_quads(64);
		}
		int32_t v = (int32_t)verts.size();
		verts.push_back(a);
		verts.push_back(b);
		verts.push_back(c);
		verts.push_back(d);
		colors.push_back(ca);
		colors.push_back(cb);
		colors.push_back(cc);
		colors.push_back(cd);
		Vector2 uv_end = uv.position + uv.size;
		uvs.push_back(uv.position);
		uvs.push_back(Vector2(uv_end.x, uv.position.y));
		uvs.push_back(uv_end);
		uvs.push_back(Vector2(uv.position.x, uv_end.y));
		Vector2 o(a.x, a.z);
		bool plain = (shares.x == 0.0f && shares.y == 0.0f && shares.z == 0.0f && shares.w == 0.0f);
		float s_vals[4] = { shares.x, shares.y, shares.z, shares.w };
		for (int k = 0; k < 4; ++k) {
			normals.push_back(normal);
			origins.push_back(o);
			custom0.push_back(c0.r);
			custom0.push_back(c0.g);
			custom0.push_back(plain ? c0.b : s_vals[k]);
			custom0.push_back(c0.a);
			custom1.push_back(c1.r);
			custom1.push_back(c1.g);
			custom1.push_back(c1.b);
			custom1.push_back(c1.a);
		}
		indices.push_back(v);
		indices.push_back(v + 1);
		indices.push_back(v + 2);
		indices.push_back(v);
		indices.push_back(v + 2);
		indices.push_back(v + 3);
	}

	void quad_pts(const Vector3 &a, const Vector3 &b, const Vector3 &c, const Vector3 &d,
			const Vector2 &ua, const Vector2 &ub, const Vector2 &uc, const Vector2 &ud,
			const Vector2 &tile_origin, const Vector3 &normal, const Color &col,
			const Color &c0, const Color &c1) {
		if (verts.empty() && verts.capacity() == 0) {
			reserve_quads(64);
		}
		int32_t v = (int32_t)verts.size();
		verts.push_back(a);
		verts.push_back(b);
		verts.push_back(c);
		verts.push_back(d);
		uvs.push_back(ua);
		uvs.push_back(ub);
		uvs.push_back(uc);
		uvs.push_back(ud);
		for (int k = 0; k < 4; ++k) {
			colors.push_back(col);
			normals.push_back(normal);
			origins.push_back(tile_origin);
			custom0.push_back(c0.r);
			custom0.push_back(c0.g);
			custom0.push_back(c0.b);
			custom0.push_back(c0.a);
			custom1.push_back(c1.r);
			custom1.push_back(c1.g);
			custom1.push_back(c1.b);
			custom1.push_back(c1.a);
		}
		indices.push_back(v);
		indices.push_back(v + 1);
		indices.push_back(v + 2);
		indices.push_back(v);
		indices.push_back(v + 2);
		indices.push_back(v + 3);
	}

	void reserve_verts(size_t n_verts, size_t n_indices) {
		verts.reserve(n_verts);
		normals.reserve(n_verts);
		colors.reserve(n_verts);
		uvs.reserve(n_verts);
		origins.reserve(n_verts);
		custom0.reserve(n_verts * 4);
		custom1.reserve(n_verts * 4);
		indices.reserve(n_indices);
	}

	void grid_quad(float x, float z, const Color &color, const Rect2 &uv,
			const Color &c0, const Color &c1, int divs,
			float y_nw, float y_ne, float y_se, float y_sw) {
		const int row_verts = divs + 1;
		const size_t v0 = verts.size();
		const size_t nv = (size_t)row_verts * (size_t)row_verts;
		const size_t i0 = indices.size();
		const size_t ni = (size_t)divs * (size_t)divs * 6;
		verts.resize(v0 + nv);
		normals.resize(v0 + nv);
		colors.resize(v0 + nv);
		uvs.resize(v0 + nv);
		origins.resize(v0 + nv);
		custom0.resize((v0 + nv) * 4);
		custom1.resize((v0 + nv) * 4);
		indices.resize(i0 + ni);

		Vector3 *vp = verts.data() + v0;
		Vector3 *np = normals.data() + v0;
		Color *cp = colors.data() + v0;
		Vector2 *up = uvs.data() + v0;
		Vector2 *op = origins.data() + v0;
		float *c0p = custom0.data() + v0 * 4;
		float *c1p = custom1.data() + v0 * 4;
		int32_t *ip = indices.data() + i0;

		const Vector3 up_vec(0.0f, 1.0f, 0.0f);
		const Vector2 origin(x, z);
		const float inv = 1.0f / (float)divs;
		for (int gz = 0; gz <= divs; ++gz) {
			float fz = (float)gz * inv;
			float vz = z + fz;
			float uv_y = uv.position.y + fz * uv.size.y;
			float y_w = y_nw + (y_sw - y_nw) * fz;
			float y_e = y_ne + (y_se - y_ne) * fz;
			for (int gx = 0; gx <= divs; ++gx) {
				float fx = (float)gx * inv;
				float vy = y_w + (y_e - y_w) * fx;
				*vp++ = Vector3(x + fx, vy, vz);
				*np++ = up_vec;
				*cp++ = color;
				*up++ = Vector2(uv.position.x + fx * uv.size.x, uv_y);
				*op++ = origin;
				c0p[0] = c0.r;
				c0p[1] = c0.g;
				c0p[2] = c0.b;
				c0p[3] = c0.a;
				c0p += 4;
				c1p[0] = c1.r;
				c1p[1] = c1.g;
				c1p[2] = c1.b;
				c1p[3] = c1.a;
				c1p += 4;
			}
		}
		int32_t base = (int32_t)v0;
		for (int gz = 0; gz < divs; ++gz) {
			for (int gx = 0; gx < divs; ++gx) {
				int32_t v00 = base + gz * row_verts + gx;
				int32_t v10 = v00 + 1;
				int32_t v11 = v00 + row_verts + 1;
				int32_t v01 = v00 + row_verts;
				ip[0] = v00;
				ip[1] = v10;
				ip[2] = v11;
				ip[3] = v00;
				ip[4] = v11;
				ip[5] = v01;
				ip += 6;
			}
		}
	}

	// Takes the squares not in `keep` (row by row from the north-west) out of the grid_quad just added.
	void keep_squares(int divs, uint32_t keep) {
		const size_t first = indices.size() - (size_t)(divs * divs * 6);
		size_t to = first;
		for (int sq = 0; sq < divs * divs; ++sq) {
			if (keep & (1u << sq)) {
				const size_t from = first + (size_t)sq * 6;
				for (int k = 0; k < 6; ++k) {
					indices[to++] = indices[from + k];
				}
			}
		}
		indices.resize(to);
	}

	Array to_arrays() const {
		if (indices.empty()) {
			return Array();
		}
		Array a;
		a.resize(Mesh::ARRAY_MAX);
		PackedVector3Array pv, pn;
		PackedColorArray pc;
		PackedVector2Array pu, po;
		PackedFloat32Array pc0, pc1;
		PackedInt32Array pi;
		copy_to_packed(verts, pv);
		copy_to_packed(normals, pn);
		copy_to_packed(colors, pc);
		copy_to_packed(uvs, pu);
		copy_to_packed(origins, po);
		copy_to_packed(custom0, pc0);
		copy_to_packed(custom1, pc1);
		copy_to_packed(indices, pi);
		a[Mesh::ARRAY_VERTEX] = pv;
		a[Mesh::ARRAY_NORMAL] = pn;
		a[Mesh::ARRAY_COLOR] = pc;
		a[Mesh::ARRAY_TEX_UV] = pu;
		a[Mesh::ARRAY_TEX_UV2] = po;
		a[Mesh::ARRAY_CUSTOM0] = pc0;
		a[Mesh::ARRAY_CUSTOM1] = pc1;
		a[Mesh::ARRAY_INDEX] = pi;
		return a;
	}
};

struct GfxView {
	int32_t layer = -1;
	int32_t priority = 0;
	bool spills = false;
	bool water = false;
	float surface = NATURAL_CODE;
	int32_t name_hash = 0;
	int32_t mat_x = 0;
	int32_t mat_y = 0;
	int32_t mat_count = 0;
	int32_t size_start = 0;
	int32_t size_count = 0;
};

struct MesherCtx {
	Vector2i coord;
	const int32_t *tile_ids = nullptr;
	const Color *colors = nullptr;
	int64_t n_colors = 0;
	const uint8_t *kind_of = nullptr;
	int64_t n_kind_of = 0;

	bool textured = false;
	bool coarse = false;
	bool shore_split = true;
	bool shore_bank_old = false;
	bool shore_fill = false;
	Vector2 slot_uv;
	const Vector3 *silo_holes = nullptr;
	int64_t n_silo_holes = 0;

	// Flattened TileGfx arrays
	int64_t n_gfx = 0;
	const uint8_t *gfx_present = nullptr;
	const int32_t *gfx_layer = nullptr;
	const int32_t *gfx_priority = nullptr;
	const uint8_t *gfx_spills = nullptr;
	const uint8_t *gfx_water = nullptr;
	const float *gfx_surface = nullptr;
	const int64_t *gfx_name_hash = nullptr;
	const int32_t *gfx_mat_x = nullptr;
	const int32_t *gfx_mat_y = nullptr;
	const int32_t *gfx_mat_count = nullptr;
	const int32_t *gfx_size_start = nullptr;
	const int32_t *gfx_size_count = nullptr;

	int64_t n_sizes = 0;
	const int32_t *size_s = nullptr;
	const float *size_prob = nullptr;
	const int32_t *size_cum_start = nullptr;
	const int32_t *size_cum_count = nullptr;
	int64_t n_cum = 0;
	const float *size_cum = nullptr;

	// Missing id tracking
	std::vector<uint8_t> missing_seen;
	std::unordered_set<int32_t> missing_seen_large;
	std::vector<int32_t> missing;

	GfxView get_gfx(int32_t id) {
		if (id >= 0 && id < n_gfx && gfx_present[id] != 0) {
			GfxView g;
			g.layer = gfx_layer[id];
			g.priority = gfx_priority[id];
			g.spills = gfx_spills[id] != 0;
			g.water = gfx_water[id] != 0;
			g.surface = gfx_surface[id];
			g.name_hash = (int32_t)gfx_name_hash[id];
			g.mat_x = gfx_mat_x[id];
			g.mat_y = gfx_mat_y[id];
			g.mat_count = gfx_mat_count[id];
			g.size_start = gfx_size_start[id];
			g.size_count = gfx_size_count[id];
			return g;
		}
		if (id >= 0) {
			if (id < 4096) {
				if ((size_t)id >= missing_seen.size()) {
					missing_seen.resize((size_t)id + 1, 0);
				}
				if (missing_seen[id] == 0) {
					missing_seen[id] = 1;
					missing.push_back(id);
				}
			} else if (missing_seen_large.insert(id).second) {
				missing.push_back(id);
			}
		}
		GfxView g;
		g.water = (id >= 0 && id < n_kind_of && kind_of[id] == 1);
		return g;
	}

	inline Color tile_color(int32_t id) const {
		if (id >= 0 && id < n_colors) {
			return colors[id];
		}
		return Color(0.35f, 0.35f, 0.3f, 1.0f);
	}

	static inline float floor_flag(const GfxView &g) {
		return (g.layer >= 0 && !g.spills && !g.water) ? 1.0f : 0.0f;
	}

	static inline double roll(int32_t ox, int32_t oy, int32_t s, int32_t salt, int32_t name_hash) {
		uint32_t h = Variant(Vector4i(ox, oy, s * 16 + salt, name_hash)).hash();
		return (double)(h & 0xffffffu) / 16777216.0;
	}

	int32_t pick(int32_t cum_start, int32_t cum_count, double r) const {
		if (cum_count <= 0 || cum_start < 0 || cum_start + cum_count > n_cum) {
			return 0;
		}
		double total = (double)size_cum[cum_start + cum_count - 1];
		for (int32_t i = 0; i < cum_count; ++i) {
			if (r * total < (double)size_cum[cum_start + i]) {
				return i;
			}
		}
		return cum_count - 1;
	}

	Vector2i compute_slot(const GfxView &g, int32_t x, int32_t y, int32_t lx, int32_t ly,
			const uint8_t *u2, const uint8_t *u4, const uint8_t *u8,
			int32_t *b4_tag, int16_t *b4_v, int32_t *b2_tag, int16_t *b2_v) const {
		if (g.mat_count > 0 && g.mat_x > 0 && g.mat_y > 0) {
			int32_t bx = (int32_t)std::floor((double)x / (double)g.mat_x);
			int32_t by = (int32_t)std::floor((double)y / (double)g.mat_y);
			uint32_t h = Variant(Vector3i(bx, by, 7001)).hash();
			int32_t v = (int32_t)(h % (uint32_t)g.mat_count);
			int32_t per_row = COLS / g.mat_x;
			if (per_row <= 0) {
				per_row = 1;
			}
			return Vector2i((v % per_row) * g.mat_x + x - bx * g.mat_x,
					(v / per_row) * g.mat_y + y - by * g.mat_y);
		}
		for (int32_t idx = 0; idx < g.size_count; ++idx) {
			int32_t e = g.size_start + idx;
			if (e < 0 || e >= n_sizes) {
				break;
			}
			int32_t s = size_s[e];
			if (s <= 0) {
				continue;
			}
			int32_t ox = (int32_t)std::floor((double)x / (double)s) * s;
			int32_t oy = (int32_t)std::floor((double)y / (double)s) * s;
			int32_t v = -1;
			if (s == 4) {
				int bi = (ly / 4) * (SIZE / 4) + (lx / 4);
				if (u4[bi] == 0) {
					continue;
				}
				if (b4_tag[bi] != e) {
					b4_tag[bi] = e;
					if (roll(ox, oy, 4, 1, g.name_hash) >= (double)size_prob[e]) {
						b4_v[bi] = -1;
					} else {
						b4_v[bi] = (int16_t)pick(size_cum_start[e], size_cum_count[e],
								roll(ox, oy, 4, 2, g.name_hash));
					}
				}
				v = b4_v[bi];
				if (v < 0) {
					continue;
				}
			} else if (s == 2) {
				int bi = (ly / 2) * (SIZE / 2) + (lx / 2);
				if (u2[bi] == 0) {
					continue;
				}
				if (b2_tag[bi] != e) {
					b2_tag[bi] = e;
					if (roll(ox, oy, 2, 1, g.name_hash) >= (double)size_prob[e]) {
						b2_v[bi] = -1;
					} else {
						b2_v[bi] = (int16_t)pick(size_cum_start[e], size_cum_count[e],
								roll(ox, oy, 2, 2, g.name_hash));
					}
				}
				v = b2_v[bi];
				if (v < 0) {
					continue;
				}
			} else {
				if (s > 1) {
					uint8_t flag = (s == 8) ? u8[(ly / 8) * (SIZE / 8) + (lx / 8)] : 0;
					if (flag == 0 || roll(ox, oy, s, 1, g.name_hash) >= (double)size_prob[e]) {
						continue;
					}
				}
				v = pick(size_cum_start[e], size_cum_count[e], roll(ox, oy, s, 2, g.name_hash));
			}
			int32_t sub_x = x - ox;
			int32_t sub_y = y - oy;
			if (s == 4) {
				return Vector2i((v % 8) * 4 + sub_x, ROW_4 + (v / 8) * 4 + sub_y);
			}
			if (s == 2) {
				return Vector2i(v * 2 + sub_x, ROW_2 + sub_y);
			}
			return Vector2i(v, ROW_1);
		}
		return Vector2i(0, ROW_1);
	}

	int32_t other_water(const int32_t *ids, int pi, int32_t layer) {
		if (layer < 0) {
			return -1;
		}
		for (int b = 0; b < 8; ++b) {
			int32_t n = ids[pi + OFFSETS[b]];
			if (n >= 0) {
				GfxView ng = get_gfx(n);
				if (ng.water && ng.layer >= 0 && ng.layer != layer) {
					return ng.layer;
				}
			}
		}
		return -1;
	}

	int32_t land_neighbour(const int32_t *ids, int pi) {
		int32_t best = -1;
		int32_t best_layer = -1;
		for (int b = 0; b < 8; ++b) {
			int32_t n = ids[pi + OFFSETS[b]];
			if (n >= 0) {
				GfxView ng = get_gfx(n);
				if (!ng.water && (best < 0 || (best_layer < 0 && ng.layer >= 0))) {
					best = n;
					best_layer = ng.layer;
				}
			}
		}
		return best;
	}

	// The ground drawn over a water tile by the land (shore_fill), from its eight neighbours' ids: the lowest natural
	// one, so the others fade over it as they do on land; paving only where no natural ground is as near. A corner's
	// only without a side. -1: no land.
	int32_t fill_ground(const int32_t *beside) {
		int32_t best = -1;
		int64_t best_rank = 0;
		for (int b = 0; b < 8; ++b) {
			if (b == 4 && best >= 0) {
				break;
			}
			const int32_t n = beside[b];
			if (n < 0 || (n < n_kind_of && kind_of[n] != 0)) {
				continue;
			}
			const GfxView ng = get_gfx(n);
			const int64_t rank = ng.layer < 0 ? INT64_MAX : (int64_t)ng.priority + (ng.spills ? 0 : (int64_t)1 << 32);
			if (best < 0 || rank < best_rank) {
				best = n;
				best_rank = rank;
			}
		}
		return best;
	}

	// The land over a water tile's edges, down to the shore in it (shore_bank.gdshaderinc, "the filled shore"): the
	// ground, paving beside it over that, and the wet shelf under their rim, each only where the shore can leave some
	// of it. `spreads`, `prio`: as the land tiles', with the grounds the water tiles are filled with.
	void fill_shore(SurfaceBuf &surface, const int32_t *ids, int pi, int land_bits, int32_t id, int32_t tx, int32_t tz,
			const int32_t *spreads, const int32_t *prio, bool extra_spread) {
		uint32_t top = 0, shelf = 0;
		for (int sq = 0; sq < SHORE_SUBDIV * SHORE_SUBDIV; ++sq) {
			const Vector2 line = square_line(land_bits, sq);
			top |= (uint32_t)(line.x <= SHORE_WANDER_MOST - SHORE_RIM) << sq;
			shelf |= (uint32_t)(line.x <= SHORE_WANDER_MOST && line.y >= -SHORE_WANDER_MOST - SHORE_RIM - 0.01f) << sq;
		}
		const GfxView g = get_gfx(id);
		const Color spread = spreading(spreads, prio, pi, g.layer, extra_spread);
		const Color plain((float)g.layer, -1.0f, -1.0f, 0.0f);
		const float mask = (float)(land_bits | SHORE_FILL);
		fill_quad(surface, id, tx, tz, spread,
				Color(mask, 0.0f, floor_flag(g), g.surface), 0.0f, top);
		fill_quad(surface, id, tx, tz, g.spills ? spread : plain, Color(mask, SHELF_UNDER_LAND, 0.0f, 0.0f), SHELF_Y, shelf);
		if (!g.spills) {
			return;
		}
		// Paving beside a natural ground goes on over the water in front of its own tiles, as each of Factorio's
		// grounds does.
		int done = 0;
		for (int b = 0; b < 8; ++b) {
			if (!(land_bits >> b & 1) || (done >> b & 1)) {
				continue;
			}
			const GfxView pg = get_gfx(ids[pi + OFFSETS[b]]);
			if (pg.spills || pg.layer < 0) {
				continue;
			}
			int part = 0;
			for (int k = b; k < 8; ++k) {
				if ((land_bits >> k & 1) && get_gfx(ids[pi + OFFSETS[k]]).layer == pg.layer) {
					part |= 1 << k;
				}
			}
			done |= part;
			uint32_t squares = 0;
			for (int sq = 0; sq < SHORE_SUBDIV * SHORE_SUBDIV; ++sq) {
				squares |= (uint32_t)(square_line(part, sq).x <= SHORE_WANDER_MOST - SHORE_RIM) << sq;
			}
			fill_quad(surface, ids[pi + OFFSETS[b]], tx, tz, Color((float)pg.layer, -1.0f, -1.0f, 0.0f),
					Color((float)(land_bits | SHORE_FILL | part << SHORE_PART), 0.0f, floor_flag(pg), pg.surface), 0.0f, top & squares);
		}
	}

	// The least and the most of shore_line in a square of the mesh (it is straight between their corners).
	static Vector2 square_line(int land, int sq) {
		const int qx = sq % SHORE_SUBDIV, qz = sq / SHORE_SUBDIV;
		const float at[4] = { shore_line(land, qx, qz), shore_line(land, qx + 1, qz),
			shore_line(land, qx, qz + 1), shore_line(land, qx + 1, qz + 1) };
		return Vector2(std::min(std::min(at[0], at[1]), std::min(at[2], at[3])), std::max(std::max(at[0], at[1]), std::max(at[2], at[3])));
	}

	// A 4 x 4 grid of ground `id` over a water tile, the squares in `keep` of it.
	void fill_quad(SurfaceBuf &surface, int32_t id, int32_t tx, int32_t tz, const Color &spread, const Color &masks,
			float y, uint32_t keep) {
		static const uint8_t NO_BLOCKS[(SIZE / 2) * (SIZE / 2)] = {};
		if (keep == 0) {
			return;
		}
		const GfxView g = get_gfx(id);
		const int32_t wx = coord.x * SIZE + tx, wz = coord.y * SIZE + tz;
		Color color = tile_color(id);
		Rect2 uv;
		if (g.layer >= 0) {
			const Vector2i s = compute_slot(g, wx, wz, tx, tz, NO_BLOCKS, NO_BLOCKS, NO_BLOCKS, nullptr, nullptr, nullptr, nullptr);
			uv = Rect2(Vector2((float)s.x, (float)s.y) * slot_uv, slot_uv);
			color = Color(1.0f, 1.0f, 1.0f, 1.0f);
		}
		surface.grid_quad((float)wx, (float)wz, color, uv, spread, masks, SHORE_SUBDIV, y, y, y, y);
		surface.keep_squares(SHORE_SUBDIV, keep);
	}

	int32_t water_neighbour(const int32_t *ids, int pi) {
		for (int b = 0; b < 8; ++b) {
			int32_t n = ids[pi + OFFSETS[b]];
			if (n >= 0 && get_gfx(n).water) {
				return n;
			}
		}
		return -1;
	}

	float share(const int32_t *ids, int pi, int32_t other) {
		int wet = 0;
		int hits = 0;
		const int ks[4] = { pi, pi + 1, pi + PADDED, pi + PADDED + 1 };
		for (int idx = 0; idx < 4; ++idx) {
			int32_t n = ids[ks[idx]];
			if (n < 0) {
				continue;
			}
			GfxView ng = get_gfx(n);
			if (ng.water) {
				wet += 1;
				if (ng.layer == other) {
					hits += 1;
				}
			}
		}
		return wet > 0 ? (float)((double)hits / (double)wet) : 0.0f;
	}

	static Color spreading(const int32_t *spreads, const int32_t *prio, int pi, int32_t own, bool extra_spread) {
		int32_t own_prio = prio[pi];
		bool any = false;
		for (int b = 0; b < 8; ++b) {
			int32_t l = spreads[pi + OFFSETS[b]];
			if (l >= 0 && l != own && prio[pi + OFFSETS[b]] > own_prio) {
				any = true;
				break;
			}
		}
		if (!any) {
			return Color((float)own, -1.0f, -1.0f, 0.0f);
		}
		int32_t layers[8];
		int32_t masks[8];
		int32_t prios[8];
		int n_layers = 0;
		for (int bit = 0; bit < 8; ++bit) {
			int n = pi + OFFSETS[bit];
			int32_t l = spreads[n];
			if (l < 0 || l == own || prio[n] <= own_prio) {
				continue;
			}
			int found = -1;
			for (int k = 0; k < n_layers; ++k) {
				if (layers[k] == l) {
					found = k;
					break;
				}
			}
			if (found < 0) {
				layers[n_layers] = l;
				masks[n_layers] = (1 << bit);
				prios[n_layers] = prio[n];
				n_layers++;
			} else {
				masks[found] |= (1 << bit);
			}
		}
		if (n_layers == 0) {
			return Color((float)own, -1.0f, -1.0f, 0.0f);
		}
		if (n_layers == 1) {
			return Color((float)own, (float)layers[0], -1.0f, (float)masks[0]);
		}
		int hi = 0;
		for (int k = 0; k < n_layers; ++k) {
			if (prios[k] > prios[hi]) {
				hi = k;
			}
		}
		int lo = (hi != 0) ? 0 : 1;
		for (int k = 0; k < n_layers; ++k) {
			if (k != hi && prios[k] > prios[lo]) {
				lo = k;
			}
		}
		// Three neighbours can meet the same corner. CUSTOM0.yz carry the
		// extra layer + 1 and its mask above the existing seven-bit layer IDs.
		// All values fit exactly in the mesh's RGBA32F attributes.
		if (extra_spread && n_layers >= 3) {
			int third = -1;
			for (int k = 0; k < n_layers; ++k) {
				if (k != lo && k != hi && (third < 0 || prios[k] > prios[third])) {
					third = k;
				}
			}
			layers[lo] += 128 * (layers[third] + 1);
			layers[hi] += 128 * masks[third];
		}
		return Color((float)own, (float)layers[lo], (float)layers[hi],
				(float)(masks[lo] + 256 * masks[hi]));
	}

	static inline int mask_kind(const uint8_t *kinds, int pi, uint8_t kind) {
		int bits = 0;
		for (int bit = 0; bit < 8; ++bit) {
			if (kinds[pi + OFFSETS[bit]] == kind) {
				bits |= (1 << bit);
			}
		}
		return bits;
	}

	void emit_holed_tile(SurfaceBuf &surface, float x, float z, const Color &color,
			const Rect2 &uv, const Color &spread, const Color &masks, bool subdivide_wet) {
		bool touched = false;
		for (int64_t hi = 0; hi < n_silo_holes; ++hi) {
			const Vector3 &h = silo_holes[hi];
			float nx = clampf_(h.x, x, x + 1.0f);
			float nz = clampf_(h.y, z, z + 1.0f);
			float dx = nx - h.x;
			float dz = nz - h.y;
			if (dx * dx + dz * dz < h.z * h.z) {
				touched = true;
				break;
			}
		}
		if (!touched) {
			if (subdivide_wet) {
				surface.grid_quad(x, z, color, uv, spread, masks, SHORE_SUBDIV, 0.0f, 0.0f, 0.0f, 0.0f);
			} else {
				surface.quad(
						Vector3(x, 0.0f, z), Vector3(x + 1.0f, 0.0f, z),
						Vector3(x + 1.0f, 0.0f, z + 1.0f), Vector3(x, 0.0f, z + 1.0f),
						Vector3(0.0f, 1.0f, 0.0f), color, color, color, color, uv, spread, masks, Vector4());
			}
			return;
		}
		Vector2 tile_origin(x, z);
		const Vector3 up(0.0f, 1.0f, 0.0f);
		int divs = subdivide_wet ? SHORE_SUBDIV : 4;
		float step = 1.0f / (float)divs;
		for (int sz = 0; sz < divs; ++sz) {
			float za = z + (float)sz * step;
			float zb = za + step;
			for (int sx = 0; sx < divs; ++sx) {
				float xa = x + (float)sx * step;
				float xb = xa + step;
				bool omitted = false;
				for (int64_t hi = 0; hi < n_silo_holes; ++hi) {
					const Vector3 &h = silo_holes[hi];
					float nx = clampf_(h.x, xa, xb);
					float nz = clampf_(h.y, za, zb);
					float dx = nx - h.x;
					float dz = nz - h.y;
					if (dx * dx + dz * dz < h.z * h.z) {
						omitted = true;
						break;
					}
				}
				if (omitted) {
					continue;
				}
				Vector2 ua = uv.position + Vector2((xa - x) * uv.size.x, (za - z) * uv.size.y);
				Vector2 ub = uv.position + Vector2((xb - x) * uv.size.x, (za - z) * uv.size.y);
				Vector2 uc = uv.position + Vector2((xb - x) * uv.size.x, (zb - z) * uv.size.y);
				Vector2 ud = uv.position + Vector2((xa - x) * uv.size.x, (zb - z) * uv.size.y);
				surface.quad_pts(
						Vector3(xa, 0.0f, za), Vector3(xb, 0.0f, za),
						Vector3(xb, 0.0f, zb), Vector3(xa, 0.0f, zb),
						ua, ub, uc, ud, tile_origin, up, color, spread, masks);
			}
		}
	}

	static inline bool corner_touches_water(const uint8_t *kinds, int cx, int cy) {
		int k = cy * PADDED + cx;
		return kinds[k] == WATER || kinds[k + 1] == WATER || kinds[k + PADDED] == WATER || kinds[k + PADDED + 1] == WATER;
	}

	static inline bool coarse_border_has_water(const uint8_t *kinds, int bx, int by, int sdx, int sdy) {
		if (sdx != 0) {
			int px = (sdx > 0) ? (SIZE + 1) : 0;
			int py0 = by * COARSE + 1;
			for (int dy = 0; dy < COARSE; ++dy) {
				if (kinds[(py0 + dy) * PADDED + px] == WATER) {
					return true;
				}
			}
			return false;
		}
		int py = (sdy > 0) ? (SIZE + 1) : 0;
		int px0 = bx * COARSE + 1;
		for (int dx = 0; dx < COARSE; ++dx) {
			if (kinds[py * PADDED + px0 + dx] == WATER) {
				return true;
			}
		}
		return false;
	}

	// `far_shore`: with shore_fill, which blocks are land and which water (far_shore.h); null: each block's commonest tile.
	void mesh_coarse(const uint8_t *kinds, const int32_t *slots_ptr, FarShore *far_shore, SurfaceBuf &land, SurfaceBuf &water) {
		constexpr int BLOCKS = SIZE / COARSE;
		land.reserve_quads(BLOCKS * BLOCKS);
		int32_t x0 = coord.x * SIZE;
		int32_t z0 = coord.y * SIZE;
		const float w = (float)COARSE;
		const Vector3 up(0.0f, 1.0f, 0.0f);
		uint8_t block_kinds[BLOCKS * BLOCKS];
		int32_t block_ids[BLOCKS * BLOCKS];
		int32_t block_best[BLOCKS * BLOCKS];
		for (int by = 0; by < BLOCKS; ++by) {
			for (int bx = 0; bx < BLOCKS; ++bx) {
				int32_t tids[16];
				int tcnt[16];
				int uniq = 0;
				int best_n = 0;
				int best_i = 0;
				int kind_n[2] = { 0, 0 }; // the commonest tile of the land and of the water
				int kind_i[2] = { 0, 0 };
				for (int y = by * COARSE; y < by * COARSE + COARSE; ++y) {
					for (int x = bx * COARSE; x < bx * COARSE + COARSE; ++x) {
						int i = y * SIZE + x;
						int32_t tid = tile_ids[i];
						int found = -1;
						for (int u = 0; u < uniq; ++u) {
							if (tids[u] == tid) {
								found = u;
								break;
							}
						}
						int n = 1;
						if (found < 0) {
							tids[uniq] = tid;
							tcnt[uniq] = 1;
							uniq++;
						} else {
							n = ++tcnt[found];
						}
						if (n > best_n) {
							best_n = n;
							best_i = i;
						}
						const uint8_t kind = kinds[(y + 1) * PADDED + x + 1];
						if (kind <= WATER && n > kind_n[kind]) {
							kind_n[kind] = n;
							kind_i[kind] = i;
						}
					}
				}
				if (far_shore != nullptr && kind_n[LAND] > 0 && kind_n[WATER] > 0 && best_n <= std::max(kind_n[LAND], kind_n[WATER])) {
					best_i = kind_i[far_shore->cell(bx, by) == FarShore::WATER ? WATER : LAND];
				}
				int bi = by * BLOCKS + bx;
				block_best[bi] = best_i;
				block_ids[bi] = tile_ids[best_i];
				block_kinds[bi] = kinds[(best_i / SIZE + 1) * PADDED + (best_i % SIZE) + 1];
			}
		}
		for (int by = 0; by < BLOCKS; ++by) {
			for (int bx = 0; bx < BLOCKS; ++bx) {
				int bi = by * BLOCKS + bx;
				uint8_t kind = block_kinds[bi];
				if (kind == VOID_KIND) {
					continue;
				}
				int32_t id = block_ids[bi];
				int32_t best_i = block_best[bi];
				GfxView g = get_gfx(id);
				Rect2 uv;
				if (g.layer >= 0) {
					int32_t s = slots_ptr[best_i];
					uv = Rect2(Vector2((float)(s % 64), (float)(s / 64)) * slot_uv, slot_uv);
				}
				float x = (float)(x0 + bx * COARSE);
				float z = (float)(z0 + by * COARSE);
				if (kind == WATER) {
					Color tc = tile_color(id);
					Color wc(tc.r, tc.g, tc.b, 0.0f);
					water.quad(
							Vector3(x, WATER_Y, z), Vector3(x + w, WATER_Y, z),
							Vector3(x + w, WATER_Y, z + w), Vector3(x, WATER_Y, z + w),
							up, wc, wc, wc, wc, uv, Color((float)g.layer, -1.0f, 0.0f, 0.0f), Color(), Vector4());
					continue;
				}
				Color color = (g.layer >= 0) ? Color(1.0f, 1.0f, 1.0f, 1.0f) : tile_color(id);
				Color plain((float)g.layer, -1.0f, -1.0f, 0.0f);
				land.quad(
						Vector3(x, 0.0f, z), Vector3(x + w, 0.0f, z),
						Vector3(x + w, 0.0f, z + w), Vector3(x, 0.0f, z + w),
						up, color, color, color, color, uv, plain,
						Color(0.0f, 0.0f, floor_flag(g), g.surface), Vector4());
				if (shore_bank_old) {
					continue;
				}
				Color bank_top = color.darkened(0.25f);
				Color bank_bottom = color.darkened(0.6f);
				for (int si = 0; si < 4; ++si) {
					int sdx = SIDE_DX[si];
					int sdy = SIDE_DY[si];
					int nbx = bx + sdx;
					int nby = by + sdy;
					bool touches_water = false;
					if (nbx >= 0 && nbx < BLOCKS && nby >= 0 && nby < BLOCKS) {
						touches_water = block_kinds[nby * BLOCKS + nbx] == WATER;
					} else {
						// (Either: the chunk beside it may be a far one, or a near one with its own tiles.)
						touches_water = coarse_border_has_water(kinds, bx, by, sdx, sdy) ||
								(far_shore != nullptr && far_shore->cell(nbx, nby) == FarShore::WATER);
					}
					if (!touches_water) {
						continue;
					}
					Vector3 side_out((float)sdx, 0.0f, (float)sdy);
					Vector3 edge = Vector3(x + w * 0.5f, 0.0f, z + w * 0.5f) + side_out * (w * 0.5f);
					Vector3 right = (-side_out).cross(up) * (w * 0.5f);
					Vector3 down(0.0f, BANK_BOTTOM, 0.0f);
					land.quad(edge - right, edge + right, edge + right + down, edge - right + down,
							side_out, bank_top, bank_top, bank_bottom, bank_bottom, uv, plain, Color(), Vector4());
				}
			}
		}
	}
};

template <int S>
void compute_uniform_block(const int32_t *tile_ids, uint8_t *out) {
	constexpr int n = SIZE / S;
	for (int by = 0; by < n; ++by) {
		for (int bx = 0; bx < n; ++bx) {
			int32_t first = tile_ids[by * S * SIZE + bx * S];
			uint8_t same = 1;
			for (int y = by * S; y < by * S + S; ++y) {
				for (int x = bx * S; x < bx * S + S; ++x) {
					if (tile_ids[y * SIZE + x] != first) {
						same = 0;
						break;
					}
				}
				if (same == 0) {
					break;
				}
			}
			out[by * n + bx] = same;
		}
	}
}

// Recessed service boxes and hanging cable couplings at the edge of a space
// platform. They share the opaque land buffer. CUSTOM0.x = -2 selects the
// fitting material and CUSTOM1.y identifies the front panel on the shader.
static void deck_fittings(SurfaceBuf &land, const Vector3 &edge, const Vector3 &out,
		const Vector3 &right, uint32_t seed) {
	const Vector3 up(0, 1, 0);
	const Vector3 across = right * 2.0f;
	const float flip = (seed & 1) ? 1.0f : -1.0f;
	const Rect2 uv(0, 0, 1, 1);
	const Color fitting(-2, -1, -1, 0);
	// Keep end clearances wider than the projection, including on inside corners.
	auto housing = [&](float centre, float width, float depth, float drop, float panel, Color metal) {
		const Vector3 origin = edge + across * centre;
		const Vector3 half = across * (width * 0.5f);
		const Vector3 front = out * depth;
		const Vector3 cap = origin - up * 0.055f;
		const Vector3 foot = origin - up * drop;
		const Vector3 lower = foot + front;
		const Vector3 upper = cap + front;
		auto face = [&](Vector3 a, Vector3 b, Vector3 c, Vector3 d, Vector3 normal, float pattern) {
			land.quad(a, b, c, d, normal, metal, metal, metal, metal, uv,
					fitting, Color(0, pattern, 0, 0), Vector4());
		};
		face(upper - half, upper + half, lower + half, lower - half, out, panel);
		face(cap - half, cap + half, upper + half, upper - half, up, 1);
		face(cap - half, upper - half, lower - half, foot - half, -across, 0);
		face(upper + half, cap + half, foot + half, lower + half, across, 0);
		if (drop > -DECK_BOTTOM) {
			Vector3 seam = origin + up * DECK_BOTTOM;
			face(seam + half, seam - half, foot - half, foot + half, -out, 0);
		}
		face(lower - half, lower + half, foot + half, foot - half, -up, 0);
	};
	const bool long_case = (seed & 6) == 0;
	const float drop = 0.34f + (long_case ? 0.43f : 0.0f) + float(seed >> 8 & 15) * 0.022f;
	const float depth = 0.10f + float(seed >> 12 & 7) * 0.010f;
	const Color metal = (seed & 32) ? Color(0.089f, 0.090f, 0.090f) : Color(0.068f, 0.073f, 0.074f);
	housing(-flip * 0.103f, 0.36f + float(seed >> 16 & 3) * 0.03f, depth, drop,
			(seed & 16) ? 2 : 3, metal);
	if ((seed & 24) != 0) {
		const float height = 0.35f + float(seed >> 19 & 31) * 0.026f;
		const Color sleeve = (seed & 64) ? Color(0.17f, 0.074f, 0.039f) : metal;
		housing(flip * 0.222f, 0.147f, 0.119f, height, 4, sleeve);
	}
}

} // namespace

void TerrainMesherNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build", "params"), &TerrainMesherNative::build);
	ClassDB::bind_static_method("TerrainMesherNative", D_METHOD("border_ranks", "tile_names"), &TerrainMesherNative::border_ranks);
	ClassDB::bind_static_method("TerrainMesherNative", D_METHOD("any_ranked", "tile_ids", "ranks"), &TerrainMesherNative::any_ranked);
	ClassDB::bind_static_method("TerrainMesherNative", D_METHOD("kinds_in", "tile_ids", "kind_of"), &TerrainMesherNative::kinds_in);
}

PackedByteArray TerrainMesherNative::border_ranks(const PackedStringArray &tile_names) {
	PackedByteArray out;
	out.resize(tile_names.size());
	uint8_t *w = out.ptrw();
	for (int64_t i = 0; i < tile_names.size(); ++i) {
		w[i] = (uint8_t)paving_border_rank(tile_names[i]);
	}
	return out;
}

bool TerrainMesherNative::any_ranked(const PackedInt32Array &tile_ids, const PackedByteArray &ranks) {
	const int32_t *ids = tile_ids.ptr();
	const uint8_t *r = ranks.ptr();
	for (int64_t i = 0; i < tile_ids.size(); ++i) {
		if (ids[i] >= 0 && ids[i] < ranks.size() && r[ids[i]] != 0) {
			return true;
		}
	}
	return false;
}

int TerrainMesherNative::kinds_in(const PackedInt32Array &tile_ids, const PackedByteArray &kind_of) {
	const int32_t *ids = tile_ids.ptr();
	const uint8_t *kinds = kind_of.ptr();
	const int64_t n = tile_ids.size(), n_kinds = kind_of.size();
	int found = 0;
	for (int64_t i = 0; i < n && found != 7; ++i) {
		const uint8_t kind = ids[i] >= 0 && ids[i] < n_kinds ? kinds[ids[i]] : LAND;
		found |= kind == 1 ? 2 : (kind == 2 ? 4 : 1);
	}
	return found;
}

Dictionary TerrainMesherNative::build(const Dictionary &params) const {
	static const StringName k_coord("coord"), k_tile_ids("tile_ids"), k_around("around"),
			k_colors("colors"), k_kind_of("kind_of"), k_slots("slots"),
			k_textured("textured"), k_coarse("coarse"), k_shore_split("shore_split"),
			k_shore_bank_old("shore_bank_old"), k_shore_fill("shore_fill"),
			k_silo_holes("silo_holes"), k_slot_uv("slot_uv"),
			k_gfx_extra_spread("gfx_extra_spread"), k_gfx_path_layer("gfx_path_layer"),
			k_gfx_paving_rank("gfx_paving_rank"), k_gfx_deck_layer("gfx_deck_layer"),
			k_gfx_present("gfx_present"), k_gfx_layer("gfx_layer"), k_gfx_priority("gfx_priority"),
			k_gfx_spills("gfx_spills"), k_gfx_water("gfx_water"), k_gfx_surface("gfx_surface"),
			k_gfx_name_hash("gfx_name_hash"), k_gfx_mat_x("gfx_mat_x"), k_gfx_mat_y("gfx_mat_y"),
			k_gfx_mat_count("gfx_mat_count"), k_gfx_size_start("gfx_size_start"),
			k_gfx_size_count("gfx_size_count"), k_size_s("size_s"), k_size_prob("size_prob"),
			k_size_cum_start("size_cum_start"), k_size_cum_count("size_cum_count"),
			k_size_cum("size_cum"), k_border_ranks("border_ranks"), k_borders("borders"),
			k_gfx_tint("gfx_tint"),
			k_land("land"), k_shore("shore"), k_water("water"), k_missing("missing");

	Dictionary out;

	PackedInt32Array tile_ids_arr = params.get(k_tile_ids, PackedInt32Array());
	if (tile_ids_arr.size() != SIZE * SIZE) {
		out[k_land] = Array();
		out[k_shore] = Array();
		out[k_water] = Array();
		out[k_slots] = PackedInt32Array();
		out[k_missing] = PackedInt32Array();
		out[k_borders] = Array();
		return out;
	}

	PackedColorArray colors_arr = params.get(k_colors, PackedColorArray());
	PackedByteArray kind_of_arr = params.get(k_kind_of, PackedByteArray());
	PackedVector3Array silo_holes_arr = params.get(k_silo_holes, PackedVector3Array());
	PackedInt32Array slots_in = params.get(k_slots, PackedInt32Array());

	PackedByteArray gfx_present_arr = params.get(k_gfx_present, PackedByteArray());
	PackedInt32Array gfx_layer_arr = params.get(k_gfx_layer, PackedInt32Array());
	PackedInt32Array gfx_priority_arr = params.get(k_gfx_priority, PackedInt32Array());
	PackedByteArray gfx_spills_arr = params.get(k_gfx_spills, PackedByteArray());
	PackedByteArray paving_rank = params.get(k_gfx_paving_rank, PackedByteArray());
	PackedByteArray gfx_water_arr = params.get(k_gfx_water, PackedByteArray());
	PackedFloat32Array gfx_surface_arr = params.get(k_gfx_surface, PackedFloat32Array());
	PackedInt64Array gfx_name_hash_arr = params.get(k_gfx_name_hash, PackedInt64Array());
	PackedInt32Array gfx_mat_x_arr = params.get(k_gfx_mat_x, PackedInt32Array());
	PackedInt32Array gfx_mat_y_arr = params.get(k_gfx_mat_y, PackedInt32Array());
	PackedInt32Array gfx_mat_count_arr = params.get(k_gfx_mat_count, PackedInt32Array());
	PackedInt32Array gfx_size_start_arr = params.get(k_gfx_size_start, PackedInt32Array());
	PackedInt32Array gfx_size_count_arr = params.get(k_gfx_size_count, PackedInt32Array());

	PackedInt32Array size_s_arr = params.get(k_size_s, PackedInt32Array());
	PackedFloat32Array size_prob_arr = params.get(k_size_prob, PackedFloat32Array());
	PackedInt32Array size_cum_start_arr = params.get(k_size_cum_start, PackedInt32Array());
	PackedInt32Array size_cum_count_arr = params.get(k_size_cum_count, PackedInt32Array());
	PackedFloat32Array size_cum_arr = params.get(k_size_cum, PackedFloat32Array());

	const bool extra_spread = (bool)params.get(k_gfx_extra_spread, false);
	const int32_t path_layer = (int32_t)params.get(k_gfx_path_layer, -1);
	const int32_t deck_layer = params.get(k_gfx_deck_layer, -1);
	MesherCtx ctx;
	ctx.coord = params.get(k_coord, Vector2i());
	ctx.tile_ids = tile_ids_arr.ptr();
	ctx.colors = colors_arr.ptr();
	ctx.n_colors = colors_arr.size();
	ctx.kind_of = kind_of_arr.ptr();
	ctx.n_kind_of = kind_of_arr.size();
	ctx.textured = (bool)params.get(k_textured, false);
	ctx.coarse = (bool)params.get(k_coarse, false);
	ctx.shore_split = (bool)params.get(k_shore_split, true);
	ctx.shore_bank_old = (bool)params.get(k_shore_bank_old, false);
	// (The two older ways need the coast on the land tiles, and their shader knows no other.)
	ctx.shore_fill = (bool)params.get(k_shore_fill, false) && ctx.textured && ctx.shore_split && !ctx.shore_bank_old;
	ctx.slot_uv = params.get(k_slot_uv, Vector2());
	ctx.silo_holes = silo_holes_arr.ptr();
	ctx.n_silo_holes = silo_holes_arr.size();

	int64_t ng = gfx_present_arr.size();
	if (gfx_layer_arr.size() < ng) ng = gfx_layer_arr.size();
	if (gfx_priority_arr.size() < ng) ng = gfx_priority_arr.size();
	if (gfx_spills_arr.size() < ng) ng = gfx_spills_arr.size();
	if (gfx_water_arr.size() < ng) ng = gfx_water_arr.size();
	if (gfx_surface_arr.size() < ng) ng = gfx_surface_arr.size();
	if (gfx_name_hash_arr.size() < ng) ng = gfx_name_hash_arr.size();
	if (gfx_mat_x_arr.size() < ng) ng = gfx_mat_x_arr.size();
	if (gfx_mat_y_arr.size() < ng) ng = gfx_mat_y_arr.size();
	if (gfx_mat_count_arr.size() < ng) ng = gfx_mat_count_arr.size();
	if (gfx_size_start_arr.size() < ng) ng = gfx_size_start_arr.size();
	if (gfx_size_count_arr.size() < ng) ng = gfx_size_count_arr.size();
	ctx.n_gfx = ng;
	ctx.gfx_present = gfx_present_arr.ptr();
	ctx.gfx_layer = gfx_layer_arr.ptr();
	ctx.gfx_priority = gfx_priority_arr.ptr();
	ctx.gfx_spills = gfx_spills_arr.ptr();
	ctx.gfx_water = gfx_water_arr.ptr();
	ctx.gfx_surface = gfx_surface_arr.ptr();
	ctx.gfx_name_hash = gfx_name_hash_arr.ptr();
	ctx.gfx_mat_x = gfx_mat_x_arr.ptr();
	ctx.gfx_mat_y = gfx_mat_y_arr.ptr();
	ctx.gfx_mat_count = gfx_mat_count_arr.ptr();
	ctx.gfx_size_start = gfx_size_start_arr.ptr();
	ctx.gfx_size_count = gfx_size_count_arr.ptr();

	int64_t ns = size_s_arr.size();
	if (size_prob_arr.size() < ns) ns = size_prob_arr.size();
	if (size_cum_start_arr.size() < ns) ns = size_cum_start_arr.size();
	if (size_cum_count_arr.size() < ns) ns = size_cum_count_arr.size();
	ctx.n_sizes = ns;
	ctx.size_s = size_s_arr.ptr();
	ctx.size_prob = size_prob_arr.ptr();
	ctx.size_cum_start = size_cum_start_arr.ptr();
	ctx.size_cum_count = size_cum_count_arr.ptr();
	ctx.n_cum = size_cum_arr.size();
	ctx.size_cum = size_cum_arr.ptr();

	// 1. _padded_ids()
	Array around = params.get(k_around, Array());
	PackedInt32Array around_arrs[9];
	const int32_t *around_ptrs[9] = {};
	for (int i = 0; i < 9; ++i) {
		if (i < around.size()) {
			around_arrs[i] = around[i];
			if (around_arrs[i].size() == SIZE * SIZE) {
				around_ptrs[i] = around_arrs[i].ptr();
			}
		}
	}
	int32_t ids[PADDED * PADDED];
	for (int py = 0; py < PADDED; ++py) {
		int ty = py - 1;
		int cy = (ty < 0) ? 0 : ((ty >= SIZE) ? 2 : 1);
		int ly = posmod_size(ty);
		for (int px = 0; px < PADDED; ++px) {
			int tx = px - 1;
			int cx = (tx < 0) ? 0 : ((tx >= SIZE) ? 2 : 1);
			const int32_t *src = around_ptrs[cy * 3 + cx];
			ids[py * PADDED + px] = (src != nullptr) ? src[ly * SIZE + posmod_size(tx)] : -1;
		}
	}

	// 2. _tile_kinds()
	uint8_t kinds[PADDED * PADDED];
	for (int i = 0; i < PADDED * PADDED; ++i) {
		int32_t id = ids[i];
		if (id < 0) {
			kinds[i] = UNKNOWN;
		} else if (id < ctx.n_kind_of && ctx.kind_of[id] == 1) {
			kinds[i] = WATER;
		} else if (id < ctx.n_kind_of && ctx.kind_of[id] == 2) {
			kinds[i] = VOID_KIND;
		} else {
			kinds[i] = LAND;
		}
	}

	// 3. spreads & prio
	int32_t spreads[PADDED * PADDED];
	int32_t prio[PADDED * PADDED];
	uint8_t tiers[PADDED * PADDED] = {};
	const uint8_t *rank = paving_rank.ptr();
	// Raised borders (paving_border_native.h): the tiles' kinds by name, frozen and coloured ones too.
	const PackedByteArray border_ranks_arr = params.get(k_border_ranks, PackedByteArray());
	const uint8_t *border_rank = border_ranks_arr.ptr();
	const bool borders = !border_ranks_arr.is_empty() && ctx.textured && !ctx.coarse;
	bool any_border = false;
	for (int i = 0; i < PADDED * PADDED; ++i) {
		if (ids[i] >= 0) {
			GfxView gi = ctx.get_gfx(ids[i]);
			if (kinds[i] == LAND && ids[i] < paving_rank.size() && gi.layer >= 0) {
				tiers[i] = rank[ids[i]];
				if (borders && ids[i] < border_ranks_arr.size() && border_rank[ids[i]] != 0) {
					tiers[i] = border_rank[ids[i]];
					any_border = true;
				}
			}
			// A stone path can contribute to a concrete joint without becoming soil
			// for floor_flag(). Its priority is below all natural surfaces.
			spreads[i] = ((gi.spills || gi.layer == path_layer) && !gi.water) ? gi.layer : -1;
			prio[i] = gi.priority;
		} else {
			spreads[i] = -1;
			prio[i] = -1;
		}
	}

	// (shore_fill) The ground each water tile by the land is filled with, the ring's too (from two tiles out), and
	// that ground as the fills see it: they fade over each other where two meet along the shore, as land tiles do.
	std::vector<int32_t> fills, fill_spreads, fill_prio;
	if (ctx.shore_fill && !ctx.coarse) {
		bool any_water = false, any_land = false;
		for (int i = 0; i < PADDED * PADDED; ++i) {
			any_water = any_water || kinds[i] == WATER;
			any_land = any_land || kinds[i] == LAND;
		}
		if (any_water && any_land) {
			fills.assign(PADDED * PADDED, -1);
			fill_spreads.assign(spreads, spreads + PADDED * PADDED);
			fill_prio.assign(prio, prio + PADDED * PADDED);
			for (int i = 0; i < PADDED * PADDED; ++i) {
				if (kinds[i] != WATER) {
					continue;
				}
				const int tx = i % PADDED - 1, tz = i / PADDED - 1;
				int32_t beside[8];
				for (int b = 0; b < 8; ++b) {
					const int x = tx + (b == 0 || b == 4 || b == 6) - (b == 1 || b == 5 || b == 7);
					const int z = tz + (b == 2 || b == 4 || b == 5) - (b == 3 || b == 6 || b == 7);
					const int32_t *src = around_ptrs[(z < 0 ? 0 : (z >= SIZE ? 2 : 1)) * 3 + (x < 0 ? 0 : (x >= SIZE ? 2 : 1))];
					beside[b] = src != nullptr ? src[posmod_size(z) * SIZE + posmod_size(x)] : -1;
				}
				fills[i] = ctx.fill_ground(beside);
				if (fills[i] >= 0) {
					const GfxView fg = ctx.get_gfx(fills[i]);
					fill_spreads[i] = fg.spills ? fg.layer : -1;
					// (Under paving, which every natural ground beside it may lap onto as before.)
					fill_prio[i] = fg.spills ? fg.priority : INT32_MIN;
				}
			}
		}
	}

	// 4. slots
	PackedInt32Array slots_out;
	const int32_t *slots_ptr = nullptr;
	if (slots_in.size() == SIZE * SIZE) {
		slots_out = slots_in;
		slots_ptr = slots_out.ptr();
	} else {
		slots_out.resize(SIZE * SIZE);
		int32_t *sw = slots_out.ptrw();
		uint8_t u2[(SIZE / 2) * (SIZE / 2)];
		uint8_t u4[(SIZE / 4) * (SIZE / 4)];
		uint8_t u8[(SIZE / 8) * (SIZE / 8)];
		compute_uniform_block<2>(ctx.tile_ids, u2);
		compute_uniform_block<4>(ctx.tile_ids, u4);
		compute_uniform_block<8>(ctx.tile_ids, u8);
		int32_t b4_tag[64];
		int16_t b4_v[64];
		int32_t b2_tag[256];
		int16_t b2_v[256];
		for (int i = 0; i < 64; ++i) {
			b4_tag[i] = -1;
		}
		for (int i = 0; i < 256; ++i) {
			b2_tag[i] = -1;
		}
		for (int i = 0; i < SIZE * SIZE; ++i) {
			GfxView gs = ctx.get_gfx(ctx.tile_ids[i]);
			if (gs.layer >= 0) {
				int tx = i % SIZE;
				int ty = i / SIZE;
				Vector2i s = ctx.compute_slot(gs, ctx.coord.x * SIZE + tx, ctx.coord.y * SIZE + ty,
						tx, ty, u2, u4, u8, b4_tag, b4_v, b2_tag, b2_v);
				sw[i] = s.x + 64 * s.y;
			} else {
				sw[i] = 0;
			}
		}
		slots_ptr = slots_out.ptr();
	}

	SurfaceBuf land, shore, water;
	if (ctx.coarse) {
		if (ctx.shore_fill) {
			FarShore far_shore(COARSE, around_ptrs, ctx.kind_of, ctx.n_kind_of);
			ctx.mesh_coarse(kinds, slots_ptr, &far_shore, land, water);
		} else {
			ctx.mesh_coarse(kinds, slots_ptr, nullptr, land, water);
		}
	} else {
		land.reserve_quads(SIZE * SIZE);
		SurfaceBuf &coast_surface = ctx.shore_split ? shore : land;
		std::vector<float> shore_corners;
		int32_t x0 = ctx.coord.x * SIZE;
		int32_t z0 = ctx.coord.y * SIZE;
		const Vector3 up(0.0f, 1.0f, 0.0f);
		bool coast_reserved = false;

		for (int ty = 0; ty < SIZE; ++ty) {
			for (int tx = 0; tx < SIZE; ++tx) {
				int32_t id = ctx.tile_ids[ty * SIZE + tx];
				GfxView g = ctx.get_gfx(id);
				int pi = (ty + 1) * PADDED + tx + 1;
				if (kinds[pi] == VOID_KIND) {
					continue;
				}
				Color color = ctx.tile_color(id);
				float x = (float)(x0 + tx);
				float z = (float)(z0 + ty);
				Rect2 uv;
				if (g.layer >= 0) {
					int32_t s = slots_ptr[ty * SIZE + tx];
					uv = Rect2(Vector2((float)(s % 64), (float)(s / 64)) * ctx.slot_uv, ctx.slot_uv);
					color = Color(1.0f, 1.0f, 1.0f, 1.0f);
				}
				if (kinds[pi] == WATER) {
					if (shore_corners.empty()) {
						shore_corners.resize((SIZE + 1) * (SIZE + 1), 0.0f);
						for (int cy = 0; cy <= SIZE; ++cy) {
							for (int cx = 0; cx <= SIZE; ++cx) {
								int k = cy * PADDED + cx;
								if (kinds[k] == LAND || kinds[k + 1] == LAND ||
										kinds[k + PADDED] == LAND || kinds[k + PADDED + 1] == LAND) {
									shore_corners[cy * (SIZE + 1) + cx] = 1.0f;
								}
							}
						}
					}
					int c = ty * (SIZE + 1) + tx;
					int32_t other = ctx.other_water(ids, pi, g.layer);
					Vector4 shares;
					if (other >= 0) {
						shares = Vector4(
								ctx.share(ids, ty * PADDED + tx, other),
								ctx.share(ids, ty * PADDED + tx + 1, other),
								ctx.share(ids, (ty + 1) * PADDED + tx + 1, other),
								ctx.share(ids, (ty + 1) * PADDED + tx, other));
					}
					// The land beside it, for the foam and shade along the shore (water.gdshader land_by).
					Color land_by(0.0f, -1.0f, 0.0f, 0.0f);
					if (ctx.textured && MesherCtx::mask_kind(kinds, pi, LAND) != 0) {
						const int32_t ground = fills.empty() ? ctx.land_neighbour(ids, pi) : fills[pi];
						land_by = Color((float)MesherCtx::mask_kind(kinds, pi, LAND), (float)ctx.get_gfx(ground).layer, 0.0f, 0.0f);
					}
					Color wc = ctx.tile_color(id);
					water.quad(
							Vector3(x, WATER_Y, z), Vector3(x + 1.0f, WATER_Y, z),
							Vector3(x + 1.0f, WATER_Y, z + 1.0f), Vector3(x, WATER_Y, z + 1.0f),
							up,
							Color(wc.r, wc.g, wc.b, shore_corners[c]),
							Color(wc.r, wc.g, wc.b, shore_corners[c + 1]),
							Color(wc.r, wc.g, wc.b, shore_corners[c + SIZE + 2]),
							Color(wc.r, wc.g, wc.b, shore_corners[c + SIZE + 1]),
							uv, Color((float)g.layer, (float)other, 0.0f, 0.0f), land_by, shares);
					int land_bits = ctx.textured ? MesherCtx::mask_kind(kinds, pi, LAND) : 0;
					if (land_bits != 0 && ctx.shore_fill) {
						if (!coast_reserved) {
							coast_reserved = true;
							coast_surface.reserve_verts((size_t)SIZE * 4 * 50, (size_t)SIZE * 4 * 192);
						}
						ctx.fill_shore(coast_surface, ids, pi, land_bits, fills[pi], tx, ty, fill_spreads.data(), fill_prio.data(), extra_spread);
					} else if (land_bits != 0) {
						int32_t lid = ctx.land_neighbour(ids, pi);
						GfxView lg = ctx.get_gfx(lid);
						Color lc = (lg.layer >= 0) ? Color(1.0f, 1.0f, 1.0f, 1.0f) : ctx.tile_color(lid);
						coast_surface.quad(
								Vector3(x, SHELF_Y, z), Vector3(x + 1.0f, SHELF_Y, z),
								Vector3(x + 1.0f, SHELF_Y, z + 1.0f), Vector3(x, SHELF_Y, z + 1.0f),
								up, lc, lc, lc, lc, Rect2(),
								Color((float)lg.layer, -1.0f, -1.0f, 0.0f),
								Color((float)land_bits, SHELF_OVER_WATER, 0.0f, 0.0f), Vector4());
					}
					continue;
				}
				if (g.layer < 0) {
					uint32_t h = Variant(Vector2i(x0 + tx, z0 + ty)).hash();
					double shade = 0.94 + 0.06 * (double)(h % 100u) / 100.0;
					color = Color((float)(color.r * shade), (float)(color.g * shade), (float)(color.b * shade), 1.0f);
				}
				Color spread = MesherCtx::spreading(spreads, prio, pi, g.layer, extra_spread);
				// One curb on the higher paved tier, starting at stone path (2)
				// against natural ground (1). CUSTOM0.w holds three exact
				// bytes in RGBA32F, independent of soil priority and spread slots.
				if (tiers[pi] >= 2) {
					int curb = 0;
					for (int bit = 0; bit < 8; ++bit) {
						uint8_t other = tiers[pi + OFFSETS[bit]];
						if (other != 0 && other < tiers[pi]) {
							curb |= 1 << bit;
						}
					}
					spread.a += (float)(curb << 16);
				}
				// With shore_fill a land tile is whole and level: the coast is on the water tiles beside it.
				int wet = (ctx.textured && !ctx.shore_fill) ? MesherCtx::mask_kind(kinds, pi, WATER) : 0;
				bool subdivide_wet = (wet != 0 && !ctx.shore_bank_old);
				if (subdivide_wet && !coast_reserved) {
					coast_reserved = true;
					coast_surface.reserve_verts(coast_surface.verts.size() + (size_t)SIZE * 4 * 81,
							coast_surface.indices.size() + (size_t)SIZE * 4 * 384);
				}
				SurfaceBuf &ground_surface = (wet != 0) ? coast_surface : land;
				Color masks((float)wet, 0.0f, MesherCtx::floor_flag(g), g.surface);
				if (any_border && tiers[pi] != 0) {
					// For the shade at the stones' feet and the painted border far off: which neighbours
					// are higher (a border stands along them) and this tile's own kind.
					int higher = 0;
					for (int bit = 0; bit < 8; ++bit) {
						if (tiers[pi + OFFSETS[bit]] >= 2 && tiers[pi + OFFSETS[bit]] > tiers[pi]) {
							higher |= 1 << bit;
						}
					}
					masks.g = (float)(4 * higher + 1024 * tiers[pi]);
				}
				if (ctx.n_silo_holes == 0) {
					if (subdivide_wet) {
						ground_surface.grid_quad(x, z, color, uv, spread, masks, SHORE_SUBDIV,
								0.0f, 0.0f, 0.0f, 0.0f);
					} else {
						ground_surface.quad(
								Vector3(x, 0.0f, z), Vector3(x + 1.0f, 0.0f, z),
								Vector3(x + 1.0f, 0.0f, z + 1.0f), Vector3(x, 0.0f, z + 1.0f),
								up, color, color, color, color, uv, spread, masks, Vector4());
					}
				} else {
					ctx.emit_holed_tile(ground_surface, x, z, color, uv, spread, masks, subdivide_wet);
				}
				Color plain((float)g.layer, -1.0f, -1.0f, 0.0f);
				if (wet != 0) {
					float y_nw = SHELF_Y;
					float y_ne = SHELF_Y;
					float y_se = SHELF_Y;
					float y_sw = SHELF_Y;
					if (!ctx.shore_bank_old) {
						if (!MesherCtx::corner_touches_water(kinds, tx, ty)) {
							y_nw = SHELF_INLAND_Y;
						}
						if (!MesherCtx::corner_touches_water(kinds, tx + 1, ty)) {
							y_ne = SHELF_INLAND_Y;
						}
						if (!MesherCtx::corner_touches_water(kinds, tx + 1, ty + 1)) {
							y_se = SHELF_INLAND_Y;
						}
						if (!MesherCtx::corner_touches_water(kinds, tx, ty + 1)) {
							y_sw = SHELF_INLAND_Y;
						}
					}
					if (subdivide_wet) {
						coast_surface.grid_quad(x, z, color, uv, plain,
								Color((float)wet, SHELF_UNDER_LAND, 0.0f, 0.0f), SHORE_SUBDIV,
								y_nw, y_ne, y_se, y_sw);
					} else {
						coast_surface.quad(
								Vector3(x, y_nw, z), Vector3(x + 1.0f, y_ne, z),
								Vector3(x + 1.0f, y_se, z + 1.0f), Vector3(x, y_sw, z + 1.0f),
								up, color, color, color, color, uv, plain,
								Color((float)wet, SHELF_UNDER_LAND, 0.0f, 0.0f), Vector4());
					}
					int32_t wid = ctx.water_neighbour(ids, pi);
					Color wtc = ctx.tile_color(wid);
					Color wc(wtc.r, wtc.g, wtc.b, 1.0f);
					GfxView wg = ctx.get_gfx(wid);
					water.quad(
							Vector3(x, WATER_Y, z), Vector3(x + 1.0f, WATER_Y, z),
							Vector3(x + 1.0f, WATER_Y, z + 1.0f), Vector3(x, WATER_Y, z + 1.0f),
							up, wc, wc, wc, wc, Rect2(),
							Color((float)wg.layer, -1.0f, 0.0f, 0.0f), Color(), Vector4());
				}
				if (kinds[pi + 1] == LAND && kinds[pi - 1] == LAND &&
						kinds[pi + PADDED] == LAND && kinds[pi - PADDED] == LAND) {
					continue;
				}
				Color bank_top = color.darkened(0.25f);
				Color bank_bottom = color.darkened(0.6f);
				for (int si = 0; si < 4; ++si) {
					int sdx = SIDE_DX[si];
					int sdy = SIDE_DY[si];
					uint8_t k = kinds[pi + sdy * PADDED + sdx];
					// (Towards the next chunk's water with shore_fill a bank too: that chunk's ground lies over it, unless
					// it is a far one, drawn without.)
					const bool leaves = tx + sdx < 0 || ty + sdy < 0 || tx + sdx >= SIZE || ty + sdy >= SIZE;
					if (k == LAND || (k == WATER && ctx.textured && !(ctx.shore_fill && leaves))) {
						continue;
					}
					Vector3 side_out((float)sdx, 0.0f, (float)sdy);
					Vector3 edge = Vector3(x + 0.5f, 0.0f, z + 0.5f) + side_out * 0.5f;
					Vector3 right = (-side_out).cross(up) * 0.5f;
					Vector3 down(0.0f, (k == VOID_KIND) ? DECK_BOTTOM : BANK_BOTTOM, 0.0f);
					land.quad(edge - right, edge + right, edge + right + down, edge - right + down,
							side_out, bank_top, bank_top, bank_bottom, bank_bottom, uv, plain, Color(), Vector4());
					if (k == VOID_KIND && deck_layer >= 0 && g.layer == deck_layer && ctx.textured) {
						const uint32_t seed = Variant(Vector3i(x0 + tx, z0 + ty, si)).hash();
						deck_fittings(land, edge, side_out, right, seed);
					}
				}
			}
		}
	}

	PavingBorderMesh stones;
	if (any_border) {
		PavingBorderInput in;
		in.x0 = ctx.coord.x * SIZE;
		in.z0 = ctx.coord.y * SIZE;
		in.shore_ragged = !ctx.shore_bank_old;
		in.tier = [&](int tx, int tz) { return (int)tiers[(tz + 1) * PADDED + tx + 1]; };
		// (Two tiles past the chunk's edges, so from the neighbours' own tiles.)
		in.wet = [&](int tx, int tz) {
			if (ctx.shore_fill) {
				return 0; // the paving's own tiles are whole and level
			}
			if (tx > 0 && tz > 0 && tx < SIZE - 1 && tz < SIZE - 1) {
				return MesherCtx::mask_kind(kinds, (tz + 1) * PADDED + tx + 1, WATER);
			}
			int bits = 0;
			for (int bit = 0; bit < 8; ++bit) {
				const int x = tx + (bit == 0 || bit == 4 || bit == 6) - (bit == 1 || bit == 5 || bit == 7);
				const int z = tz + (bit == 2 || bit == 4 || bit == 5) - (bit == 3 || bit == 6 || bit == 7);
				const int32_t *src = around_ptrs[(z < 0 ? 0 : (z >= SIZE ? 2 : 1)) * 3 + (x < 0 ? 0 : (x >= SIZE ? 2 : 1))];
				const int32_t id = src != nullptr ? src[posmod_size(z) * SIZE + posmod_size(x)] : -1;
				if (id >= 0 && id < ctx.n_kind_of && ctx.kind_of[id] == 1) {
					bits |= 1 << bit;
				}
			}
			return bits;
		};
		const PackedColorArray tints = params.get(k_gfx_tint, PackedColorArray());
		if (!tints.is_empty()) {
			in.tint = [&](int tx, int tz) {
				const int32_t id = ids[(tz + 1) * PADDED + tx + 1];
				return id >= 0 && id < tints.size() ? tints[id] : Color(1.0f, 1.0f, 1.0f, 1.0f);
			};
		}
		in.hole = [&](double x, double z) {
			for (int64_t i = 0; i < ctx.n_silo_holes; ++i) {
				const Vector3 &h = ctx.silo_holes[i];
				const double r = (double)h.z + 0.3;
				if ((x - h.x) * (x - h.x) + (z - h.y) * (z - h.y) < r * r) {
					return true;
				}
			}
			return false;
		};
		paving_border_build(in, stones);
	}

	PackedInt32Array missing_out;
	copy_to_packed(ctx.missing, missing_out);

	out[k_land] = land.to_arrays();
	out[k_shore] = shore.to_arrays();
	out[k_water] = water.to_arrays();
	out[k_borders] = stones.to_arrays();
	out[k_slots] = slots_out;
	out[k_missing] = missing_out;
	return out;
}
