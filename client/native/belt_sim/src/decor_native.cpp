// SPDX-License-Identifier: GPL-3.0-or-later
#include "decor_native.h"

#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/multi_mesh_instance3d.hpp>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/plane.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector4.hpp>
#include <godot_cpp/variant/vector4i.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <utility>
#include <vector>

using namespace godot;

namespace {

constexpr int DECOR_CHUNK = 32;
constexpr double FULL_DISTANCE = 80.0;
constexpr double HALF_DISTANCE = 136.0;
constexpr double SHEET_NEAR_DIST = 24.0;
constexpr double SHEET_MID_DIST = 80.0;
constexpr double SHEET_HYSTERESIS = 16.0;
constexpr int SHEET_SIZE_NEAR = 1024;
constexpr int SHEET_SIZE_MID_COMPRESSED = 512;
constexpr int SHEET_SIZE_MID_PLAIN = 512;
constexpr int SHEET_SIZE_FAR = 256;
constexpr double CULL_STEP = 0.5;
constexpr double CULL_MARGIN = 0.01;
constexpr double GH_RANGE_STEP = 0.5;
constexpr int GH_BLOCK = 32;

inline int floor_div_i(int a, int b) {
	int q = a / b;
	return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q;
}

inline int posmod_i(int64_t a, int b) {
	int64_t m = a % b;
	return (int)(m < 0 ? m + b : m);
}

inline double chunk_distance_d(const Vector2i &c, const Vector2 &at) {
	const Rect2 area(Vector2((float)(c.x * DECOR_CHUNK), (float)(c.y * DECOR_CHUNK)),
			Vector2((float)DECOR_CHUNK, (float)DECOR_CHUNK));
	const Vector2 ctr = area.get_center();
	const Vector2 half = area.size * 0.5f;
	const Vector2 near = ctr + (at - ctr).clamp(-half, half);
	return (double)near.distance_to(at);
}

inline int sheet_size_for_d(double d, bool at_finite, int current_size, bool compressed) {
	if (!at_finite) {
		return SHEET_SIZE_MID_PLAIN;
	}
	const int mid = compressed ? SHEET_SIZE_MID_COMPRESSED : SHEET_SIZE_MID_PLAIN;
	if (current_size <= 0) {
		if (d <= SHEET_NEAR_DIST) {
			return SHEET_SIZE_NEAR;
		}
		return d <= SHEET_MID_DIST ? mid : SHEET_SIZE_FAR;
	}
	if (current_size >= SHEET_SIZE_NEAR) {
		if (d <= SHEET_NEAR_DIST + SHEET_HYSTERESIS) {
			return SHEET_SIZE_NEAR;
		}
		return d <= SHEET_MID_DIST ? mid : SHEET_SIZE_FAR;
	}
	if (current_size > SHEET_SIZE_FAR) {
		if (d <= SHEET_NEAR_DIST) {
			return SHEET_SIZE_NEAR;
		}
		if (d > SHEET_MID_DIST + SHEET_HYSTERESIS) {
			return SHEET_SIZE_FAR;
		}
		return mid;
	}
	if (d <= SHEET_NEAR_DIST) {
		return SHEET_SIZE_NEAR;
	}
	return d <= SHEET_MID_DIST ? mid : SHEET_SIZE_FAR;
}

inline void cull_due_at(const Vector2i &c, double due, Dictionary &cull_due, Dictionary &cull_buckets) {
	cull_due[c] = due;
	const int64_t b = (int64_t)std::floor(due / CULL_STEP);
	const Variant lv = cull_buckets.get(b, Variant());
	if (lv.get_type() == Variant::ARRAY) {
		Array list = lv;
		list.append(c);
	} else {
		Array list;
		list.append(c);
		cull_buckets[b] = list;
	}
}

struct CullCfg {
	double distance = 192.0;
	bool full_detail = false;
	bool cull_changed = true;
	bool sheet_enabled = true;
	bool sheet_compress = false;
	bool tight_cull = false;
	bool behind_active = false;
	double cull_odo = 0.0;
	StringName sn_hidden;
	StringName sn_pending_hide;
};

bool cull_one_impl(const Vector2i &c, Node3D *node, const Vector2 &at, bool reschedule,
		Dictionary &shares, const Dictionary &sheet_size, Dictionary &bake_dirty,
		Dictionary &cull_due, Dictionary &cull_buckets, Object *behind_cull, const CullCfg &cfg) {
	const double d = chunk_distance_d(c, at);
	if (cfg.cull_changed) {
		if (reschedule) {
			double slack = std::abs(d - cfg.distance);
			if (!cfg.full_detail) {
				slack = std::min(slack, std::min(std::abs(d - FULL_DISTANCE), std::abs(d - HALF_DISTANCE)));
			}
			if (cfg.sheet_enabled && sheet_size.has(c)) {
				slack = std::min(slack, std::min(
						std::min(std::abs(d - SHEET_NEAR_DIST), std::abs(d - SHEET_NEAR_DIST - SHEET_HYSTERESIS)),
						std::min(std::abs(d - SHEET_MID_DIST), std::abs(d - SHEET_MID_DIST - SHEET_HYSTERESIS))));
			}
			cull_due_at(c, cfg.cull_odo + std::max(slack - CULL_MARGIN, 0.0), cull_due, cull_buckets);
		} else {
			cull_due_at(c, cfg.cull_odo, cull_due, cull_buckets);
		}
	}

	const double share = (d > cfg.distance) ? 0.0
			: ((d <= FULL_DISTANCE || cfg.full_detail) ? 1.0
					: ((d <= HALF_DISTANCE) ? 0.5 : 0.25));

	bool behind = false;
	if (cfg.tight_cull && cfg.behind_active && behind_cull != nullptr) {
		behind = (bool)behind_cull->call(cfg.sn_hidden, c);
	}
	const bool vis = share > 0.0 && !behind;
	node->set_visible(vis);

	if (behind && cfg.cull_changed && behind_cull != nullptr && behind_cull->has_method(cfg.sn_pending_hide)) {
		if ((bool)behind_cull->call(cfg.sn_pending_hide, c)) {
			cull_due_at(c, cfg.cull_odo, cull_due, cull_buckets);
		}
	}

	if (share > 0.0) {
		const double prev_share = shares.has(c) ? (double)shares[c] : -1.0;
		if (prev_share != share) {
			shares[c] = share;
			const int32_t child_n = node->get_child_count();
			for (int32_t ci = 0; ci < child_n; ci++) {
				MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(node->get_child(ci));
				if (mmi != nullptr) {
					Ref<MultiMesh> mm = mmi->get_multimesh();
					if (mm.is_valid()) {
						mm->set_visible_instance_count((int32_t)std::ceil((double)mm->get_instance_count() * share));
					}
				}
			}
		}
	}

	if (cfg.sheet_enabled && share > 0.0 && sheet_size.has(c)) {
		const int cur_sz = (int)(int64_t)sheet_size[c];
		const int want = sheet_size_for_d(d, at.is_finite(), cur_sz, cfg.sheet_compress);
		if (want != cur_sz) {
			bake_dirty[c] = true;
		}
	}

	return vis;
}

inline void fill_mask_box(int32_t *mask_p, const Rect2i &box, const Rect2i &area) {
	const Rect2i o = box.intersection(area);
	if (o.size.x <= 0 || o.size.y <= 0) {
		return;
	}
	const uint32_t wmask = (o.size.x >= DECOR_CHUNK) ? 0xFFFFFFFFu : ((1u << o.size.x) - 1u);
	const uint32_t bits = wmask << (o.position.x - area.position.x);
	const int y0 = o.position.y - area.position.y;
	const int y1 = o.get_end().y - area.position.y;
	for (int y = y0; y < y1; y++) {
		mask_p[y] = (int32_t)((uint32_t)mask_p[y] | bits);
	}
}

// A cached track stamp stores (dx, dz, proximity) at tile centres. Max is
// the union of overlapping pieces, including switches and chunk seams.
static void stamp_track(const PackedInt32Array &stamp, const Vector4i &piece, const Rect2i &area,
		bool local, PackedByteArray &field, Array &outgoing) {
	const int32_t *data = stamp.ptr();
	bool spills = false;
	uint8_t *pixels = field.is_empty() ? nullptr : field.ptrw();
	for (int64_t i = 0; i + 2 < stamp.size(); i += 3) {
		const int x = piece.x + data[i] - area.position.x;
		const int z = piece.y + data[i + 1] - area.position.y;
		if ((unsigned)x >= DECOR_CHUNK || (unsigned)z >= DECOR_CHUNK) {
			spills = true;
			continue;
		}
		if (!pixels) {
			field.resize(DECOR_CHUNK * DECOR_CHUNK);
			field.fill(0);
			pixels = field.ptrw();
		}
		uint8_t &sample = pixels[z * DECOR_CHUNK + x];
		sample = std::max(sample, (uint8_t)data[i + 2]);
	}
	if (local && spills) {
		outgoing.append(piece);
	}
}

inline Rect2i building_footprint(const Vector2 &pos, int dir, const Vector4 &f) {
	int w = (int)f.x;
	int h = (int)f.y;
	Vector2 off(f.z, f.w);
	switch (posmod_i(dir, 16)) {
		case 4: {
			off = Vector2(-off.y, off.x);
			const int t = w;
			w = h;
			h = t;
			break;
		}
		case 8: {
			off = -off;
			break;
		}
		case 12: {
			off = Vector2(off.y, -off.x);
			const int t = w;
			w = h;
			h = t;
			break;
		}
		default:
			break;
	}
	const Vector2 centre = pos + off;
	return Rect2i(
			(int)std::llround((double)centre.x - (double)w * 0.5),
			(int)std::llround((double)centre.y - (double)h * 0.5),
			w, h);
}

} // namespace

// Godot's hash(Vector2i / Vector3i): murmur3 per component, then fmix32 (core/templates/hashfuncs.h).
static inline uint32_t rotl(uint32_t x, int r) { return (x << r) | (x >> (32 - r)); }
static inline uint32_t murmur_one(uint32_t p_in, uint32_t p_seed) {
	p_in *= 0xcc9e2d51u;
	p_in = rotl(p_in, 15);
	p_in *= 0x1b873593u;
	p_seed ^= p_in;
	p_seed = rotl(p_seed, 13);
	return p_seed * 5u + 0xe6546b64u;
}
static inline uint32_t fmix(uint32_t h) {
	h ^= h >> 16;
	h *= 0x85ebca6bu;
	h ^= h >> 13;
	h *= 0xc2b2ae35u;
	h ^= h >> 16;
	return h;
}
static const uint32_t SEED = 0x7F07C65u;
static inline uint32_t h2(int x, int y) {
	uint32_t h = murmur_one((uint32_t)x, SEED);
	h = murmur_one((uint32_t)y, h);
	return fmix(h);
}
static inline uint32_t h3(int x, int y, int z) {
	uint32_t h = murmur_one((uint32_t)x, SEED);
	h = murmur_one((uint32_t)y, h);
	h = murmur_one((uint32_t)z, h);
	return fmix(h);
}

// Apart from one another in the hashes of one tile's pieces: more than any single use's number (3 to 41).
static const int PIECE_SEEDS = 43;

int64_t DecorNative::hash2(int p_x, int p_y) const { return h2(p_x, p_y); }
int64_t DecorNative::hash3(int p_x, int p_y, int p_z) const { return h3(p_x, p_y, p_z); }

Dictionary DecorNative::place(const PackedInt32Array &p_list, int p_cx, int p_cy, const PackedInt32Array &p_mask, double p_density, int p_pieces) const {
	std::vector<int32_t> ids;
	std::vector<std::vector<int32_t>> tiles;
	const int32_t *l = p_list.ptr();
	const int n = p_list.size();
	const int32_t *mask = p_mask.ptr();
	const bool mask_ok = p_mask.size() >= CHUNK;
	const int dens = (int)(p_density * 1000.0);
	const bool thin = p_density < 1.0;
	const int most = std::min(std::max(p_pieces, 1), 255);
	auto slot = [&](int id) -> size_t {
		size_t s = 0;
		while (s < ids.size() && ids[s] != id) {
			s++;
		}
		return s;
	};
	// How many pieces of a tile each kind may have, so that a chunk stays within MAX_PIECES of it: known only for the
	// kinds that would pass it (ids of their own here, not `ids`, whose order is that of the pieces kept).
	std::vector<std::pair<int, int>> limits;
	if ((int64_t)(n / 4) * most > MAX_PIECES) {
		std::vector<std::pair<int, std::vector<int>>> counts; // per kind, how many tiles want 1, 2 ... 255 pieces
		for (int i = 0; i + 3 < n; i += 4) {
			size_t s = 0;
			while (s < counts.size() && counts[s].first != l[i]) {
				s++;
			}
			if (s == counts.size()) {
				counts.emplace_back(l[i], std::vector<int>(256, 0));
			}
			counts[s].second[std::min(std::max(l[i + 3], 1), most)]++;
		}
		for (const auto &c : counts) {
			int64_t tiles_left = 0, total = 0;
			for (int a = 1; a <= most; a++) {
				tiles_left += c.second[a];
			}
			int limit = 0;
			// One piece more for every tile that wants it, as long as they all fit (a first one always).
			while (limit < most && (limit == 0 || total + tiles_left <= MAX_PIECES)) {
				limit++;
				total += tiles_left;
				tiles_left -= c.second[limit];
			}
			if (limit < most) {
				limits.emplace_back(c.first, limit);
			}
		}
	}
	for (int i = 0; i + 3 < n; i += 4) {
		int id = l[i], lx = l[i + 1], ly = l[i + 2];
		// Factorio's amount is a byte; a list without one means a single piece.
		int amount = std::min(std::max(l[i + 3], 1), most);
		for (const auto &m : limits) {
			if (m.first == id) {
				amount = std::min(amount, m.second);
			}
		}
		if (lx >= 0 && lx < CHUNK && ly >= 0 && ly < CHUNK && mask_ok && (((uint32_t)mask[ly] >> lx) & 1u) == 1u) {
			continue;
		}
		int x = p_cx * CHUNK + lx;
		int y = p_cy * CHUNK + ly;
		int kept = 0;
		int32_t keep[255];
		for (int k = 0; k < amount; k++) {
			if (!thin || posmod_i(k == 0 ? h2(x, y) : h3(x, y, 3 + k * PIECE_SEEDS), 1000) < dens) {
				keep[kept++] = k;
			}
		}
		if (kept == 0) {
			continue;
		}
		const size_t s = slot(id);
		if (s == ids.size()) {
			ids.push_back(id);
			tiles.emplace_back();
		}
		for (int k = 0; k < kept; k++) {
			tiles[s].push_back(x);
			tiles[s].push_back(y);
			tiles[s].push_back(keep[k]);
		}
	}
	PackedInt32Array out_ids;
	Array out_tiles;
	for (size_t s = 0; s < ids.size(); s++) {
		out_ids.push_back(ids[s]);
		PackedInt32Array t;
		t.resize((int64_t)tiles[s].size());
		std::copy(tiles[s].begin(), tiles[s].end(), t.ptrw());
		out_tiles.push_back(t);
	}
	Dictionary d;
	d["ids"] = out_ids;
	d["tiles"] = out_tiles;
	return d;
}

Dictionary DecorNative::fill_group(const PackedInt32Array &p_tiles, const Dictionary &p_cfg, const PackedFloat32Array &p_uvs,
		const PackedFloat32Array &p_sizes, const PackedFloat32Array &p_shifts, const Array &p_blocks) const {
	const int cx = p_cfg["cx"];
	const int cy = p_cfg["cy"];
	const bool upright = p_cfg["upright"];
	const bool has_flat = p_cfg["has_flat"];
	const double lift0 = p_cfg["lift"];
	const double grass_height = p_cfg["grass_height"];
	const bool carpet = p_cfg["grass_carpet"];
	int rising = p_cfg["rising"];
	const bool flat_near = p_cfg["flat_near"];
	const int model_count = p_cfg["model_count"];
	const double model_scale = p_cfg["model_scale"];
	const double model_hs = p_cfg["model_hs"];
	const Vector2 model_shift = p_cfg["model_shift"];
	const bool has_models = model_count > 0;
	const bool scatter = p_cfg.get("scatter", false);
	const int seed = ((int)((int64_t)p_cfg.get("seed", 0) & 0xffff)) << 14;
	const int count = p_tiles.size() / PIECE;
	const int32_t *tl = p_tiles.ptr();
	const float *uvs = p_uvs.ptr();
	const float *sizes = p_sizes.ptr();
	const float *shifts = p_shifts.ptr();
	const int nuv = p_uvs.size() / 4;
	const int nsize = p_sizes.size() / 2;
	const int nshift = p_shifts.size() / 2;
	const int vmod = std::max(nuv, 1);

	std::vector<int> order(count);
	for (int i = 0; i < count; i++) {
		order[i] = i;
	}
	std::vector<uint32_t> key(count);
	for (int i = 0; i < count; i++) {
		key[i] = h3(tl[i * PIECE], tl[i * PIECE + 1], 5 + tl[i * PIECE + 2] * PIECE_SEEDS);
	}
	// Which picture a piece shows, and where on its tile it stands: from its place alone, so every client
	// and every rebuild draws the same.
	auto salt = [&](int k, int use) -> int { return seed + use + tl[k * PIECE + 2] * PIECE_SEEDS; };
	auto variant = [&](int k) -> int { return posmod_i(h3(tl[k * PIECE], tl[k * PIECE + 1], salt(k, 11)), vmod); };
	const double keep_off = p_cfg.get("keep_off", 0.0);
	auto along = [&](int k, int use) -> double {
		return scatter ? ((double)(h3(tl[k * PIECE], tl[k * PIECE + 1], salt(k, use)) & 1023u) + 0.5) / 1024.0 : 0.5;
	};
	std::stable_sort(order.begin(), order.end(), [&](int a, int b) { return key[a] < key[b]; });

	// Blocked-tile masks, 9 of them.
	PackedInt32Array bm[9];
	for (int i = 0; i < 9 && i < p_blocks.size(); i++) {
		bm[i] = p_blocks[i];
	}
	auto blocked = [&](int x, int y) -> bool {
		int dx = floor_div_i(x, CHUNK) - cx;
		int dy = floor_div_i(y, CHUNK) - cy;
		if (dx < -1 || dx > 1 || dy < -1 || dy > 1) {
			return false;
		}
		const PackedInt32Array &m = bm[(dy + 1) * 3 + (dx + 1)];
		return m.size() == CHUNK && (((uint32_t)m[posmod_i(y, CHUNK)] >> posmod_i(x, CHUNK)) & 1u) == 1u;
	};

	PackedInt32Array edge_tiles;
	if (grass_height > 0.0 && flat_near && !carpet) {
		std::vector<int> clear, edge;
		const double lean = grass_height * 0.9 + 0.1;
		for (int k : order) {
			int x = tl[k * PIECE], y = tl[k * PIECE + 1];
			int v = variant(k);
			float sx = v < nsize ? sizes[v * 2] : 1.0f, sy = v < nsize ? sizes[v * 2 + 1] : 1.0f;
			float hx = sx * 0.5f, hy = sy * 0.5f;
			float shx = v < nshift ? shifts[v * 2] : 0.0f, shy = v < nshift ? shifts[v * 2 + 1] : 0.0f;
			float ox = (float)(x + along(k, 37)) + shx, oy = (float)(y + along(k, 41)) + shy;
			bool hit = false;
			int ty0 = (int)std::floor((double)oy - (double)hy);
			int ty1 = (int)std::floor((double)oy + (double)hy + lean);
			int tx0 = (int)std::floor((double)ox - (double)hx);
			int tx1 = (int)std::floor((double)ox + (double)hx);
			for (int ty = ty0; ty <= ty1 && !hit; ty++) {
				for (int tx = tx0; tx <= tx1; tx++) {
					if (blocked(tx, ty)) {
						hit = true;
						break;
					}
				}
			}
			if (hit) {
				edge.push_back(k);
				edge_tiles.push_back(x);
				edge_tiles.push_back(y);
			} else {
				clear.push_back(k);
			}
		}
		if (!edge.empty()) {
			order = clear;
			order.insert(order.end(), edge.begin(), edge.end());
			rising = std::min(rising, (int)clear.size());
		}
	}

	PackedFloat32Array buffer;
	buffer.resize((int64_t)count * STRIDE);
	float *buf = buffer.ptrw();
	std::vector<float> edge_floats;
	int edge_mask = 0;
	const double x0c = (double)(cx * CHUNK), z0c = (double)(cy * CHUNK);
	const double x1c = x0c + CHUNK, z1c = z0c + CHUNK;
	std::vector<std::vector<float>> buckets(has_models ? model_count : 0);
	const double TAU_ = 6.283185307179586476925286766559;

	for (int j = 0; j < count; j++) {
		const int k = order[j];
		const int x = tl[k * PIECE], y = tl[k * PIECE + 1];
		const int v = variant(k);
		double px = x + along(k, 37), py = y + along(k, 41);
		if (scatter && keep_off > 0.0) {
			const double was_x = px, was_y = py;
			int sides = 0;
			if (blocked(x - 1, y)) {
				px = std::max(px, x + keep_off);
				sides |= 1;
			}
			if (blocked(x + 1, y)) {
				px = std::min(px, x + 1.0 - keep_off);
				sides |= 2;
			}
			if (blocked(x, y - 1)) {
				py = std::max(py, y + keep_off);
				sides |= 4;
			}
			if (blocked(x, y + 1)) {
				py = std::min(py, y + 1.0 - keep_off);
				sides |= 8;
			}
			if (px != was_x || py != was_y) {
				edge_tiles.push_back(x);
				edge_tiles.push_back(y);
				edge_tiles.push_back(sides);
				edge_tiles.push_back(tl[k * PIECE + 2]);
			}
		}
		float sizex = 1.0f, sizey = 1.0f;
		if (v < nsize) {
			sizex = sizes[v * 2];
			sizey = sizes[v * 2 + 1];
		}
		float shx = 0.0f, shy = 0.0f;
		if (v < nshift) {
			shx = shifts[v * 2];
			shy = shifts[v * 2 + 1];
		}
		double lift = lift0 + 0.0012 * posmod_i(h2(x, y), 4);
		float ox = (float)(px + (double)shx), oy = (float)lift, oz = (float)(py + (double)shy);
		float sx = sizex, sy = 1.0f, sz = sizey;
		if (upright) {
			oy = 0.0f;
			oz = (float)py;
			sx = sizex;
			sy = sizey;
			sz = 1.0f;
		}
		float *o = buf + (int64_t)j * STRIDE;
		o[0] = sx;
		o[3] = ox;
		o[5] = sy;
		o[7] = oy;
		o[10] = sz;
		o[11] = oz;
		float u0 = 0, u1 = 0, u2 = 0, u3 = 0;
		if (v < nuv) {
			u0 = uvs[v * 4];
			u1 = uvs[v * 4 + 1];
			u2 = uvs[v * 4 + 2];
			u3 = uvs[v * 4 + 3];
		}
		o[12] = u0;
		o[13] = u1;
		o[14] = u2;
		o[15] = j < rising ? (float)(1.0 + (double)u3) : 0.0f;
		if (has_models && (upright || j < rising)) {
			int mv = posmod_i(h3(x, y, salt(k, 19)), model_count);
			double ang = (double)(h3(x, y, salt(k, 23)) & 0xffff) / 65536.0 * TAU_;
			double cs = std::cos(ang), sn = std::sin(ang);
			double js = (0.86 + 0.28 * ((double)(h3(x, y, salt(k, 29)) & 0xffff) / 65536.0)) * model_scale;
			double jy = js * model_hs;
			double phase = (double)(h3(x, y, salt(k, 31)) & 0xffff) / 65536.0;
			double mox = px + (double)model_shift.x;
			double moz = py + (double)model_shift.y;
			std::vector<float> &b = buckets[mv];
			const float vals[16] = { (float)(cs * js), 0.0f, (float)(sn * js), (float)mox,
				0.0f, (float)jy, 0.0f, 0.0f,
				(float)(-sn * js), 0.0f, (float)(cs * js), (float)moz,
				(float)phase, 0.0f, 0.0f, 0.0f };
			b.insert(b.end(), vals, vals + 16);
		}
		if (!upright && has_flat) {
			double min_x = (double)ox - (double)sx * 0.5, max_x = (double)ox + (double)sx * 0.5;
			double min_z = (double)oz - (double)sz * 0.5, max_z = (double)oz + (double)sz * 0.5;
			int ddx0 = min_x < x0c ? -1 : 0;
			int ddx1 = max_x > x1c ? 1 : 0;
			int ddy0 = min_z < z0c ? -1 : 0;
			int ddy1 = max_z > z1c ? 1 : 0;
			if (ddx0 != 0 || ddx1 != 0 || ddy0 != 0 || ddy1 != 0) {
				for (int dy = ddy0; dy <= ddy1; dy++) {
					for (int dx = ddx0; dx <= ddx1; dx++) {
						if (dx != 0 || dy != 0) {
							edge_mask |= 1 << ((dy + 1) * 3 + (dx + 1));
						}
					}
				}
				const float ev[16] = { sx, 0.0f, 0.0f, ox, 0.0f, sy, 0.0f, oy, 0.0f, 0.0f, sz, oz, o[12], o[13], o[14], o[15] };
				edge_floats.insert(edge_floats.end(), ev, ev + 16);
			}
		}
	}

	Dictionary d;
	d["buffer"] = buffer;
	d["rising"] = rising;
	d["edge_tiles"] = edge_tiles;
	PackedFloat32Array ef;
	ef.resize((int64_t)edge_floats.size());
	if (!edge_floats.empty()) {
		std::copy(edge_floats.begin(), edge_floats.end(), ef.ptrw());
	}
	d["edge_floats"] = ef;
	d["edge_mask"] = edge_mask;
	Array out_buckets;
	for (auto &b : buckets) {
		PackedFloat32Array pb;
		pb.resize((int64_t)b.size());
		if (!b.empty()) {
			std::copy(b.begin(), b.end(), pb.ptrw());
		}
		out_buckets.push_back(pb);
	}
	d["buckets"] = out_buckets;
	return d;
}

PackedByteArray DecorNative::tint_pixels(const PackedByteArray &p_rgba, const PackedFloat32Array &p_tint, bool p_overlay, int p_from, int p_to) const {
	PackedByteArray out = p_rgba;
	if (p_tint.size() < 4) {
		return out;
	}
	uint8_t lut[4][256];
	for (int c = 0; c < 4; c++) {
		const double t = p_tint[c];
		for (int i = 0; i < 256; i++) {
			const double b = i / 255.0;
			double v = b * t;
			if (p_overlay && c < 3) {
				v = b < 0.5 ? 2.0 * b * t : 1.0 - 2.0 * (1.0 - b) * (1.0 - t);
			}
			lut[c][i] = (uint8_t)std::lround(std::min(std::max(v, 0.0), 1.0) * 255.0);
		}
	}
	const int64_t from = std::max(p_from, 0), to = std::min((int64_t)p_to, (int64_t)(p_rgba.size() / 4));
	uint8_t *p = out.ptrw();
	for (int64_t i = from; i < to; i++) {
		for (int c = 0; c < 4; c++) {
			p[i * 4 + c] = lut[c][p[i * 4 + c]];
		}
	}
	return out;
}

PackedFloat32Array DecorNative::look_of_pixels(const PackedByteArray &p_rgba, int p_from, int p_to) const {
	double linear[256];
	for (int i = 0; i < 256; i++) {
		const double v = i / 255.0;
		linear[i] = v <= 0.04045 ? v / 12.92 : std::pow((v + 0.055) / 1.055, 2.4);
	}
	double sum[6] = { 0, 0, 0, 0, 0, 0 }, weight = 0.0;
	const uint8_t *p = p_rgba.ptr();
	const int64_t from = std::max(p_from, 0), to = std::min((int64_t)p_to, (int64_t)(p_rgba.size() / 4));
	for (int64_t i = from; i < to; i++) {
		const uint8_t *q = p + i * 4;
		if (q[3] == 0 || std::max(q[0], std::max(q[1], q[2])) <= 8) {
			continue; // empty, or the picture's baked shadow
		}
		const double a = q[3] / 255.0;
		for (int c = 0; c < 3; c++) {
			sum[c] += q[c] / 255.0 * a;
			sum[c + 3] += linear[q[c]] * a;
		}
		weight += a;
	}
	PackedFloat32Array out;
	for (double v : sum) {
		out.push_back(weight > 0.0 ? (float)(v / weight) : 0.0f);
	}
	return out;
}

Dictionary DecorNative::build_mask(int p_cx, int p_cy, const PackedInt32Array &p_tiles, const PackedByteArray &p_floors,
		const Array &p_recs, const Dictionary &p_foot, const Dictionary &p_silos,
		const PackedInt32Array &p_spill_in, bool p_rocket_vfx_enhanced) const {
	PackedInt32Array mask;
	mask.resize(CHUNK);
	mask.fill(0);
	int32_t *mask_p = mask.ptrw();

	const int64_t kinds = p_floors.size();
	if (p_tiles.size() == CHUNK * CHUNK && kinds > 0 && std::memchr(p_floors.ptr(), 1, (size_t)kinds) != nullptr) {
		const int32_t *tp = p_tiles.ptr();
		const uint8_t *fp = p_floors.ptr();
		for (int y = 0; y < CHUNK; y++) {
			uint32_t row = 0;
			const int o = y * CHUNK;
			for (int x = 0; x < CHUNK; x++) {
				const int32_t id = tp[o + x];
				if (id >= 0 && (int64_t)id < kinds && fp[id] == 1) {
					row |= (1u << x);
				}
			}
			mask_p[y] = (int32_t)row;
		}
	}

	const Rect2i area(p_cx * CHUNK, p_cy * CHUNK, CHUNK, CHUNK);
	std::vector<int32_t> spill_vec;
	auto stamp = [&](const Rect2i &box) {
		fill_mask_box(mask_p, box, area);
		if (!area.encloses(box)) {
			const Vector2i end = box.get_end();
			spill_vec.insert(spill_vec.end(), { box.position.x, box.position.y, end.x, end.y });
		}
	};
	const StringName sn_proto_id("proto_id");
	const StringName sn_pos("pos");
	const StringName sn_dir("dir");
	const int64_t rn = p_recs.size();
	PackedByteArray track;
	Array track_spill;

	for (int64_t i = 0; i < rn; i++) {
		const Variant &rv = p_recs[i];
		// Neighbouring pieces arrive as immutable (x, z, prototype, orientation)
		// records. Never forward them a second time.
		if (rv.get_type() == Variant::VECTOR4I) {
			const Vector4i piece = rv;
			const Variant f = p_foot.get(piece.z, Variant());
			if (f.get_type() == Variant::ARRAY) {
				const Array directions = f;
				if (piece.w >= 0 && piece.w < directions.size() && directions[piece.w].get_type() == Variant::PACKED_INT32_ARRAY) {
					stamp_track(directions[piece.w], piece, area, false, track, track_spill);
				}
			}
			continue;
		}
		if (rv.get_type() != Variant::OBJECT) {
			continue;
		}
		Object *rec = rv;
		if (rec == nullptr) {
			continue;
		}
		const Variant pid_v = rec->get(sn_proto_id);
		const Vector2 pos = rec->get(sn_pos);
		const int dir = (int)(int64_t)rec->get(sn_dir);
		if (p_rocket_vfx_enhanced && p_silos.has(pid_v)) {
			const int sx = (int)std::floor((double)pos.x);
			const int sy = (int)std::floor((double)pos.y);
			const Rect2i octs[3] = {
				Rect2i(sx - 2, sy - 4, 5, 8),
				Rect2i(sx - 3, sy - 3, 7, 6),
				Rect2i(sx - 4, sy - 2, 9, 4)
			};
			for (const Rect2i &oct : octs) {
				stamp(oct);
			}
			continue;
		}
		const Variant fv = p_foot.get(pid_v, Variant());
		if (fv.get_type() == Variant::VECTOR4) {
			stamp(building_footprint(pos, dir, (Vector4)fv));
		} else if (fv.get_type() == Variant::ARRAY) {
			// Ground rails use the same eight orientations as the model library.
			const Array directions = fv;
			if (directions.size() != 8) {
				continue;
			}
			const int facing = posmod_i(dir, 16) / 2;
			const Vector2i origin((int)std::llround(pos.x), (int)std::llround(pos.y));
			if (directions[facing].get_type() == Variant::PACKED_INT32_ARRAY) {
				const Vector4i piece(origin.x, origin.y, (int)(int64_t)pid_v, facing);
				stamp_track(directions[facing], piece, area, true, track, track_spill);
				continue;
			}
			const Array runs = directions[facing];
			for (int64_t k = 0; k < runs.size(); ++k) {
				Rect2i box = runs[k];
				box.position += origin;
				stamp(box);
			}
		}
	}

	const int64_t sn = p_spill_in.size();
	const int32_t *sp = p_spill_in.ptr();
	for (int64_t i = 0; i + 3 < sn; i += 4) {
		fill_mask_box(mask_p, Rect2i(sp[i], sp[i + 1], sp[i + 2] - sp[i], sp[i + 3] - sp[i + 1]), area);
	}

	PackedInt32Array spill;
	spill.resize((int64_t)spill_vec.size());
	if (!spill_vec.empty()) {
		std::copy(spill_vec.begin(), spill_vec.end(), spill.ptrw());
	}

	Dictionary out;
	if (!track.is_empty()) {
		// Keep the hard-edged building/floor mask for the GPU. Suppress
		// individual decorations at track centres, but let the shader trim
		// neighbouring grass patches at the interpolated ballast edge.
		out["solid"] = mask;
		mask_p = mask.ptrw();
		const uint8_t *pixels = track.ptr();
		for (int z = 0; z < CHUNK; ++z) {
			uint32_t row = (uint32_t)mask_p[z];
			for (int x = 0; x < CHUNK; ++x) {
				if (pixels[z * CHUNK + x] >= 128) {
					row |= 1u << x;
				}
			}
			mask_p[z] = (int32_t)row;
		}
	}
	out["track"] = track;
	out["track_spill"] = track_spill;
	out["mask"] = mask;
	out["spill"] = spill;
	return out;
}

Dictionary DecorNative::cull_step(const Dictionary &p_chunks, Dictionary p_shares, const Dictionary &p_sheet_size,
		Dictionary p_bake_dirty, const Dictionary &p_composited, Dictionary p_cull_due,
		Dictionary p_cull_buckets, const Dictionary &p_state, Object *p_behind_cull) const {
	const Vector2 at = p_state.get("at", Vector2());
	const Vector2 culled_at = p_state.get("culled_at", Vector2(INFINITY, INFINITY));
	const double distance = (double)p_state.get("distance", 192.0);
	const double culled_distance = (double)p_state.get("culled_distance", -1.0);
	const bool cull_changed = (bool)p_state.get("cull_changed", true);
	double cull_odo = (double)p_state.get("cull_odo", 0.0);
	int64_t cull_next = (int64_t)p_state.get("cull_next", 0);
	const int cull_behind = (int)(int64_t)p_state.get("cull_behind", -1);
	const bool behind_active = (bool)p_state.get("behind_active", false);

	CullCfg cfg;
	cfg.distance = distance;
	cfg.full_detail = (bool)p_state.get("full_detail", false);
	cfg.cull_changed = cull_changed;
	cfg.sheet_enabled = (bool)p_state.get("sheet_enabled", true);
	cfg.sheet_compress = (bool)p_state.get("sheet_compress", false);
	cfg.tight_cull = (bool)p_state.get("tight_cull", false);
	cfg.behind_active = behind_active;
	cfg.cull_odo = cull_odo;
	cfg.sn_hidden = StringName("hidden");
	cfg.sn_pending_hide = StringName("pending_hide");

	Array vis_changed;
	const bool check_comp = !p_composited.is_empty();
	int64_t looked = 0;
	const int behind_i = behind_active ? 1 : 0;

	if (!cull_changed) {
		const Array keys = p_chunks.keys();
		const int64_t kn = keys.size();
		looked = kn;
		for (int64_t i = 0; i < kn; i++) {
			const Vector2i c = keys[i];
			Node3D *node = Object::cast_to<Node3D>(p_chunks[keys[i]]);
			if (node == nullptr) {
				continue;
			}
			const bool vis = cull_one_impl(c, node, at, true, p_shares, p_sheet_size, p_bake_dirty,
					p_cull_due, p_cull_buckets, p_behind_cull, cfg);
			if (check_comp && p_composited.has(c)) {
				Array pair;
				pair.resize(2);
				pair[0] = c;
				pair[1] = vis;
				vis_changed.append(pair);
			}
		}
		Dictionary out;
		out["looked"] = looked;
		out["culled_at"] = at;
		out["culled_distance"] = distance;
		out["cull_odo"] = cull_odo;
		out["cull_next"] = cull_next;
		out["cull_behind"] = cull_behind;
		out["vis_changed"] = vis_changed;
		return out;
	}

	const bool full = !culled_at.is_finite() || distance != culled_distance || behind_i != cull_behind;
	if (culled_at.is_finite()) {
		cull_odo += (double)at.distance_to(culled_at);
		cfg.cull_odo = cull_odo;
	}
	const int64_t last = (int64_t)std::floor(cull_odo / CULL_STEP);

	if (full) {
		p_cull_due.clear();
		p_cull_buckets.clear();
		cull_next = last;
		const Array keys = p_chunks.keys();
		const int64_t kn = keys.size();
		looked = kn;
		for (int64_t i = 0; i < kn; i++) {
			const Vector2i c = keys[i];
			Node3D *node = Object::cast_to<Node3D>(p_chunks[keys[i]]);
			if (node == nullptr) {
				continue;
			}
			const bool vis = cull_one_impl(c, node, at, true, p_shares, p_sheet_size, p_bake_dirty,
					p_cull_due, p_cull_buckets, p_behind_cull, cfg);
			if (check_comp && p_composited.has(c)) {
				Array pair;
				pair.resize(2);
				pair[0] = c;
				pair[1] = vis;
				vis_changed.append(pair);
			}
		}
	} else {
		std::vector<int64_t> due_buckets;
		if (last - cull_next + 1 > p_cull_buckets.size()) {
			const Array bkeys = p_cull_buckets.keys();
			for (int64_t i = 0; i < bkeys.size(); i++) {
				const int64_t b = (int64_t)bkeys[i];
				if (b <= last) {
					due_buckets.push_back(b);
				}
			}
			std::sort(due_buckets.begin(), due_buckets.end());
		} else {
			for (int64_t b = cull_next; b <= last; b++) {
				due_buckets.push_back(b);
			}
		}

		for (int64_t b : due_buckets) {
			const Variant lv = p_cull_buckets.get(b, Variant());
			if (lv.get_type() != Variant::ARRAY) {
				continue;
			}
			p_cull_buckets.erase(b);
			const Array list = lv;
			const int64_t ln = list.size();
			Array keep;
			for (int64_t i = 0; i < ln; i++) {
				const Vector2i c = list[i];
				const Variant due_v = p_cull_due.get(c, Variant());
				if (due_v.get_type() == Variant::NIL) {
					continue;
				}
				const double due = (double)due_v;
				if ((int64_t)std::floor(due / CULL_STEP) != b) {
					continue;
				}
				const Variant nv = p_chunks.get(c, Variant());
				Node3D *node = (nv.get_type() == Variant::OBJECT) ? Object::cast_to<Node3D>(nv) : nullptr;
				if (node == nullptr) {
					p_cull_due.erase(c);
					continue;
				}
				if (due <= cull_odo) {
					looked += 1;
					const bool vis = cull_one_impl(c, node, at, true, p_shares, p_sheet_size, p_bake_dirty,
							p_cull_due, p_cull_buckets, p_behind_cull, cfg);
					if (check_comp && p_composited.has(c)) {
						Array pair;
						pair.resize(2);
						pair[0] = c;
						pair[1] = vis;
						vis_changed.append(pair);
					}
				} else {
					keep.append(c);
				}
			}
			if (!keep.is_empty()) {
				const Variant cur_v = p_cull_buckets.get(b, Variant());
				if (cur_v.get_type() == Variant::ARRAY) {
					Array into = cur_v;
					into.append_array(keep);
				} else {
					p_cull_buckets[b] = keep;
				}
			}
		}
		cull_next = last;
	}

	Dictionary out;
	out["looked"] = looked;
	out["culled_at"] = at;
	out["culled_distance"] = distance;
	out["cull_odo"] = cull_odo;
	out["cull_next"] = cull_next;
	out["cull_behind"] = behind_i;
	out["vis_changed"] = vis_changed;
	return out;
}

bool DecorNative::cull_one(const Vector2i &p_c, Object *p_node, const Vector2 &p_at, const Vector2 &p_culled_at,
		Dictionary p_shares, const Dictionary &p_sheet_size, Dictionary p_bake_dirty,
		Dictionary p_cull_due, Dictionary p_cull_buckets, double p_cull_odo,
		Object *p_behind_cull, const Dictionary &p_cfg) const {
	Node3D *node = Object::cast_to<Node3D>(p_node);
	if (node == nullptr) {
		return false;
	}
	CullCfg cfg;
	cfg.distance = (double)p_cfg.get("distance", 192.0);
	cfg.full_detail = (bool)p_cfg.get("full_detail", false);
	cfg.cull_changed = (bool)p_cfg.get("cull_changed", true);
	cfg.sheet_enabled = (bool)p_cfg.get("sheet_enabled", true);
	cfg.sheet_compress = (bool)p_cfg.get("sheet_compress", false);
	cfg.tight_cull = (bool)p_cfg.get("tight_cull", false);
	cfg.behind_active = (bool)p_cfg.get("behind_active", false);
	cfg.cull_odo = p_cull_odo;
	cfg.sn_hidden = StringName("hidden");
	cfg.sn_pending_hide = StringName("pending_hide");
	return cull_one_impl(p_c, node, p_at, p_at == p_culled_at, p_shares, p_sheet_size, p_bake_dirty,
			p_cull_due, p_cull_buckets, p_behind_cull, cfg);
}

void DecorNative::cull_grass(const Dictionary &p_grass, const Vector2 &p_at, double p_grass_range,
		const Array &p_planes, Object *p_behind_cull, bool p_tight_cull, const Dictionary &p_gh,
		double p_margin) const {
	const Array keys = p_grass.keys();
	const int64_t kn = keys.size();
	if (kn <= 0) {
		return;
	}
	std::vector<Plane> planes;
	planes.reserve((size_t)p_planes.size());
	for (int64_t i = 0; i < p_planes.size(); i++) {
		if (p_planes[i].get_type() == Variant::PLANE) {
			Plane pl = (Plane)p_planes[i];
			if (p_margin != 0.0) {
				pl = Plane(pl.normal, pl.d + (real_t)p_margin);
			}
			planes.push_back(pl);
		}
	}

	const bool gh_on = (bool)p_gh.get("on", false);
	const bool gh_blocks = (bool)p_gh.get("blocks", false);
	const Vector2 gh_lift = p_gh.get("lift", Vector2());
	const Vector2i gh_b0 = p_gh.get("b0", Vector2i());
	const Vector2i gh_n = p_gh.get("n", Vector2i());
	const PackedFloat32Array gh_range = p_gh.get("range", PackedFloat32Array());
	const bool gh_fading = (bool)p_gh.get("fading", false);
	const bool gh_p_on = (bool)p_gh.get("p_on", false);
	const Vector2i gh_p_b0 = p_gh.get("p_b0", Vector2i());
	const Vector2i gh_p_n = p_gh.get("p_n", Vector2i());
	const PackedFloat32Array gh_p_range = p_gh.get("p_range", PackedFloat32Array());
	const float *gr_p = gh_range.ptr();
	const int64_t gr_sz = gh_range.size();
	const float *pr_p = gh_p_range.ptr();
	const int64_t pr_sz = gh_p_range.size();

	const StringName sn_hidden("hidden");
	const double inf_d = std::numeric_limits<double>::infinity();

	for (int64_t i = 0; i < kn; i++) {
		const Vector2i c = keys[i];
		Node3D *node = Object::cast_to<Node3D>(p_grass[keys[i]]);
		if (node == nullptr) {
			continue;
		}
		if (chunk_distance_d(c, p_at) > p_grass_range + p_margin ||
				(p_tight_cull && p_behind_cull != nullptr && (bool)p_behind_cull->call(sn_hidden, c))) {
			node->set_visible(false);
			continue;
		}
		if (planes.empty()) {
			node->set_visible(true);
			continue;
		}

		AABB area(Vector3((float)(c.x * CHUNK) - 2.0f, -2.0f, (float)(c.y * CHUNK) - 2.0f),
				Vector3((float)CHUNK + 4.0f, 6.0f, (float)CHUNK + 4.0f));
		if (gh_on) {
			Vector2 r(0.0f, 0.0f);
			if (!gh_blocks) {
				r = gh_lift;
			} else {
				const int x0 = floor_div_i((int)std::floor((double)area.position.x), GH_BLOCK);
				const int z0 = floor_div_i((int)std::floor((double)area.position.z), GH_BLOCK);
				const int x1 = std::max(floor_div_i((int)std::floor((double)area.get_end().x - 0.001), GH_BLOCK), x0);
				const int z1 = std::max(floor_div_i((int)std::floor((double)area.get_end().z - 0.001), GH_BLOCK), z0);
				double lo = inf_d;
				double hi = -inf_d;
				for (int bz = z0; bz <= z1; bz++) {
					for (int bx = x0; bx <= x1; bx++) {
						const int lx = bx - gh_b0.x;
						const int lz = bz - gh_b0.y;
						if (lx < 0 || lz < 0 || lx >= gh_n.x || lz >= gh_n.y) {
							lo = std::min(lo, 0.0);
							hi = std::max(hi, 0.0);
						} else {
							const int64_t k = (int64_t)(lz * gh_n.x + lx) * 2;
							if (k + 1 < gr_sz) {
								lo = std::min(lo, (double)gr_p[k]);
								hi = std::max(hi, (double)gr_p[k + 1]);
							}
						}
						if (gh_fading) {
							const int plx = bx - gh_p_b0.x;
							const int plz = bz - gh_p_b0.y;
							if (!gh_p_on || plx < 0 || plz < 0 || plx >= gh_p_n.x || plz >= gh_p_n.y) {
								lo = std::min(lo, 0.0);
								hi = std::max(hi, 0.0);
							} else {
								const int64_t kp = (int64_t)(plz * gh_p_n.x + plx) * 2;
								if (kp + 1 < pr_sz) {
									lo = std::min(lo, (double)pr_p[kp]);
									hi = std::max(hi, (double)pr_p[kp + 1]);
								}
							}
						}
					}
				}
				r = Vector2(
						(float)(std::floor(lo / GH_RANGE_STEP) * GH_RANGE_STEP),
						(float)(std::ceil(hi / GH_RANGE_STEP) * GH_RANGE_STEP));
			}
			if (r.x != 0.0f || r.y != 0.0f) {
				area.position.y += r.x;
				area.size.y += r.y - r.x;
			}
		}

		bool seen = true;
		for (const Plane &p : planes) {
			if (p.is_point_over(area.get_support(-p.normal))) {
				seen = false;
				break;
			}
		}
		node->set_visible(seen);
	}
}

void DecorNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("place", "list", "cx", "cy", "mask", "density", "pieces"), &DecorNative::place);
	ClassDB::bind_method(D_METHOD("fill_group", "tiles", "cfg", "uvs", "sizes", "shifts", "blocks"), &DecorNative::fill_group);
	ClassDB::bind_method(D_METHOD("build_mask", "cx", "cy", "tiles", "floors", "recs", "foot", "silos", "spill_in", "rocket_vfx_enhanced"),
			&DecorNative::build_mask);
	ClassDB::bind_method(D_METHOD("cull_step", "chunks", "shares", "sheet_size", "bake_dirty", "composited",
								 "cull_due", "cull_buckets", "state", "behind_cull"),
			&DecorNative::cull_step);
	ClassDB::bind_method(D_METHOD("cull_one", "c", "node", "at", "culled_at", "shares", "sheet_size", "bake_dirty",
								 "cull_due", "cull_buckets", "cull_odo", "behind_cull", "cfg"),
			&DecorNative::cull_one);
	ClassDB::bind_method(D_METHOD("cull_grass", "grass", "at", "grass_range", "planes", "behind_cull", "tight_cull", "gh", "margin"),
			&DecorNative::cull_grass, DEFVAL(0.0));
	ClassDB::bind_method(D_METHOD("tint_pixels", "rgba", "tint", "overlay", "from", "to"), &DecorNative::tint_pixels);
	ClassDB::bind_method(D_METHOD("look_of_pixels", "rgba", "from", "to"), &DecorNative::look_of_pixels);
	ClassDB::bind_method(D_METHOD("hash2", "x", "y"), &DecorNative::hash2);
	ClassDB::bind_method(D_METHOD("hash3", "x", "y", "z"), &DecorNative::hash3);
}
