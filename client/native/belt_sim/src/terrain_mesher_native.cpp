// TerrainMesherNative: see terrain_mesher_native.h. Read scripts/world/terrain_mesher.gd and
// scripts/world/terrain_textures.gd (TileGfx) beside this.
// GPL-3.0, like the rest of Zenith.
#include "terrain_mesher_native.h"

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

	static Color spreading(const int32_t *spreads, const int32_t *prio, int pi, int32_t own) {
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

	void mesh_coarse(const uint8_t *kinds, const int32_t *slots_ptr, SurfaceBuf &land, SurfaceBuf &water) {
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
					}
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
						touches_water = coarse_border_has_water(kinds, bx, by, sdx, sdy);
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

} // namespace

void TerrainMesherNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build", "params"), &TerrainMesherNative::build);
}

Dictionary TerrainMesherNative::build(const Dictionary &params) const {
	static const StringName k_coord("coord"), k_tile_ids("tile_ids"), k_around("around"),
			k_colors("colors"), k_kind_of("kind_of"), k_slots("slots"),
			k_textured("textured"), k_coarse("coarse"), k_shore_split("shore_split"),
			k_shore_bank_old("shore_bank_old"),
			k_silo_holes("silo_holes"), k_slot_uv("slot_uv"),
			k_gfx_present("gfx_present"), k_gfx_layer("gfx_layer"), k_gfx_priority("gfx_priority"),
			k_gfx_spills("gfx_spills"), k_gfx_water("gfx_water"), k_gfx_surface("gfx_surface"),
			k_gfx_name_hash("gfx_name_hash"), k_gfx_mat_x("gfx_mat_x"), k_gfx_mat_y("gfx_mat_y"),
			k_gfx_mat_count("gfx_mat_count"), k_gfx_size_start("gfx_size_start"),
			k_gfx_size_count("gfx_size_count"), k_size_s("size_s"), k_size_prob("size_prob"),
			k_size_cum_start("size_cum_start"), k_size_cum_count("size_cum_count"),
			k_size_cum("size_cum"),
			k_land("land"), k_shore("shore"), k_water("water"), k_missing("missing");

	Dictionary out;

	PackedInt32Array tile_ids_arr = params.get(k_tile_ids, PackedInt32Array());
	if (tile_ids_arr.size() != SIZE * SIZE) {
		out[k_land] = Array();
		out[k_shore] = Array();
		out[k_water] = Array();
		out[k_slots] = PackedInt32Array();
		out[k_missing] = PackedInt32Array();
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
	for (int i = 0; i < PADDED * PADDED; ++i) {
		if (ids[i] >= 0) {
			GfxView gi = ctx.get_gfx(ids[i]);
			spreads[i] = (gi.spills && !gi.water) ? gi.layer : -1;
			prio[i] = gi.priority;
		} else {
			spreads[i] = -1;
			prio[i] = -1;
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
		ctx.mesh_coarse(kinds, slots_ptr, land, water);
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
					Color wc = ctx.tile_color(id);
					water.quad(
							Vector3(x, WATER_Y, z), Vector3(x + 1.0f, WATER_Y, z),
							Vector3(x + 1.0f, WATER_Y, z + 1.0f), Vector3(x, WATER_Y, z + 1.0f),
							up,
							Color(wc.r, wc.g, wc.b, shore_corners[c]),
							Color(wc.r, wc.g, wc.b, shore_corners[c + 1]),
							Color(wc.r, wc.g, wc.b, shore_corners[c + SIZE + 2]),
							Color(wc.r, wc.g, wc.b, shore_corners[c + SIZE + 1]),
							uv, Color((float)g.layer, (float)other, 0.0f, 0.0f), Color(), shares);
					int land_bits = ctx.textured ? MesherCtx::mask_kind(kinds, pi, LAND) : 0;
					if (land_bits != 0) {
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
				Color spread = MesherCtx::spreading(spreads, prio, pi, g.layer);
				int wet = ctx.textured ? MesherCtx::mask_kind(kinds, pi, WATER) : 0;
				bool subdivide_wet = (wet != 0 && !ctx.shore_bank_old);
				if (subdivide_wet && !coast_reserved) {
					coast_reserved = true;
					coast_surface.reserve_verts(coast_surface.verts.size() + (size_t)SIZE * 4 * 81,
							coast_surface.indices.size() + (size_t)SIZE * 4 * 384);
				}
				SurfaceBuf &ground_surface = (wet != 0) ? coast_surface : land;
				Color masks((float)wet, 0.0f, MesherCtx::floor_flag(g), g.surface);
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
					if (k == LAND || (k == WATER && ctx.textured)) {
						continue;
					}
					Vector3 side_out((float)sdx, 0.0f, (float)sdy);
					Vector3 edge = Vector3(x + 0.5f, 0.0f, z + 0.5f) + side_out * 0.5f;
					Vector3 right = (-side_out).cross(up) * 0.5f;
					Vector3 down(0.0f, (k == VOID_KIND) ? DECK_BOTTOM : BANK_BOTTOM, 0.0f);
					land.quad(edge - right, edge + right, edge + right + down, edge - right + down,
							side_out, bank_top, bank_top, bank_bottom, bank_bottom, uv, plain, Color(), Vector4());
				}
			}
		}
	}

	PackedInt32Array missing_out;
	copy_to_packed(ctx.missing, missing_out);

	out[k_land] = land.to_arrays();
	out[k_shore] = shore.to_arrays();
	out[k_water] = water.to_arrays();
	out[k_slots] = slots_out;
	out[k_missing] = missing_out;
	return out;
}
