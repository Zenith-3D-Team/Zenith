// SPDX-License-Identifier: GPL-3.0-or-later
#include "map_layers_native.h"

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/error_macros.hpp>
#include <godot_cpp/variant/char_string.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>

using namespace godot;

static constexpr double TILE_CHUNK = 32.0;

static inline uint64_t splitmix64(uint64_t x) {
	x += 0x9e3779b97f4a7c15ULL;
	x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
	x = (x ^ (x >> 27)) * 0x94d049bb133111ebULL;
	return x ^ (x >> 31);
}

static inline uint64_t fnv1a(uint64_t p_h, const void *p_data, size_t p_bytes) {
	const uint8_t *b = (const uint8_t *)p_data;
	for (size_t i = 0; i < p_bytes; i++) {
		p_h ^= (uint64_t)b[i];
		p_h *= 1099511628211ULL;
	}
	return p_h;
}

static inline uint64_t hash_str(uint64_t p_h, const String &p_s) {
	CharString cs = p_s.utf8();
	const int len = cs.length();
	p_h = fnv1a(p_h, &len, sizeof(len));
	if (len > 0 && cs.get_data() != nullptr) {
		p_h = fnv1a(p_h, cs.get_data(), (size_t)len);
	}
	return p_h;
}

static inline std::string std_str(const String &p_s) {
	CharString cs = p_s.utf8();
	return std::string(cs.get_data() ? cs.get_data() : "", (size_t)cs.length());
}

static inline bool var_to_i64(const Variant &p_v, int64_t &p_out) {
	const Variant::Type t = p_v.get_type();
	if (t == Variant::INT) {
		p_out = (int64_t)p_v;
		return true;
	}
	if (t == Variant::FLOAT) {
		const double d = (double)p_v;
		if (!std::isfinite(d)) {
			return false;
		}
		p_out = (int64_t)d;
		return true;
	}
	return false;
}

// --- MapLayers: spatial chunk-overlay indexing & hashing ---

void MapLayersNative::clear_overlays() {
	overlay_chunks.clear();
	charted_set.clear();
}

int MapLayersNative::set_chunk_chart(Vector2i p_chunk, bool p_charted, int64_t p_pollution, const Variant &p_overlays) {
	const int64_t k = key_of(p_chunk.x, p_chunk.y);
	if (p_charted) {
		charted_set.insert(k);
	} else {
		charted_set.erase(k);
	}
	auto it = overlay_chunks.find(k);
	uint64_t old_sigs[8] = { 0, 0, 0, 0, 0, 0, 0, 0 };
	bool had = false;
	if (it != overlay_chunks.end()) {
		had = true;
		std::memcpy(old_sigs, it->second.sigs, sizeof(old_sigs));
	}

	ChunkOverlays co;
	co.x = p_chunk.x;
	co.y = p_chunk.y;
	co.charted = p_charted;
	co.pollution = p_pollution;

	uint64_t he = 14695981039346656037ULL;
	uint64_t ht = 14695981039346656037ULL;
	uint64_t hl = 14695981039346656037ULL;
	uint64_t hw = 14695981039346656037ULL;
	uint64_t hp = 14695981039346656037ULL;
	uint64_t ha = 14695981039346656037ULL;

	if (p_overlays.get_type() == Variant::ARRAY) {
		Array list = p_overlays;
		const int64_t n = list.size();
		for (int64_t i = 0; i < n; i++) {
			const Variant &rv = list[i];
			if (rv.get_type() != Variant::ARRAY) {
				continue;
			}
			Array r = rv;
			if (r.size() < 3) {
				continue;
			}
			const String ks = r[0];
			const float x = (float)(double)r[1];
			const float y = (float)(double)r[2];
			if (ks == "e") {
				const float rad = r.size() >= 4 ? (float)(double)r[3] : 0.0f;
				co.e_pts.push_back(x);
				co.e_pts.push_back(y);
				co.e_pts.push_back(rad);
				const float vals[3] = { x, y, rad };
				he = fnv1a(he, vals, sizeof(vals));
			} else if (ks == "t") {
				const float rad = r.size() >= 4 ? (float)(double)r[3] : 0.0f;
				co.t_pts.push_back(x);
				co.t_pts.push_back(y);
				co.t_pts.push_back(rad);
				const float vals[3] = { x, y, rad };
				ht = fnv1a(ht, vals, sizeof(vals));
			} else if (ks == "a") {
				const float rad = r.size() >= 4 ? (float)(double)r[3] : 0.0f;
				co.a_pts.push_back(x);
				co.a_pts.push_back(y);
				co.a_pts.push_back(rad);
				const float vals[3] = { x, y, rad };
				ha = fnv1a(ha, vals, sizeof(vals));
			} else if (ks == "l") {
				const float r_log = r.size() >= 4 ? (float)(double)r[3] : 0.0f;
				const float r_con = r.size() >= 5 ? (float)(double)r[4] : 0.0f;
				co.l_pts.push_back(x);
				co.l_pts.push_back(y);
				co.l_pts.push_back(r_log);
				co.l_pts.push_back(r_con);
				const float vals[4] = { x, y, r_log, r_con };
				hl = fnv1a(hl, vals, sizeof(vals));
			} else if (ks == "w") {
				if (r.size() >= 5) {
					const float x2 = (float)(double)r[3];
					const float y2 = (float)(double)r[4];
					co.w_segs.push_back(x);
					co.w_segs.push_back(y);
					co.w_segs.push_back(x2);
					co.w_segs.push_back(y2);
					const float vals[4] = { x, y, x2, y2 };
					hw = fnv1a(hw, vals, sizeof(vals));
				}
			} else {
				MarkEntry me;
				me.x = x;
				me.y = y;
				if (ks == "b") {
					me.kind = 0;
				} else if (ks == "g") {
					me.kind = 1;
					me.s1 = r.size() > 3 ? (int32_t)(int64_t)r[3] : 0;
					me.s2 = r.size() > 4 ? (int32_t)(int64_t)r[4] : 0;
				} else if (ks == "c") {
					me.kind = 2;
					me.text = r.size() > 3 ? (String)r[3] : String();
				} else if (ks == "s") {
					me.kind = 3;
					me.text = r.size() > 3 ? (String)r[3] : String();
					me.s1 = r.size() > 4 ? (int32_t)(int64_t)r[4] : 0;
				} else {
					continue;
				}
				co.marks.push_back(me);
				hp = fnv1a(hp, &me.kind, sizeof(me.kind));
				hp = fnv1a(hp, &me.x, sizeof(me.x));
				hp = fnv1a(hp, &me.y, sizeof(me.y));
				hp = fnv1a(hp, &me.s1, sizeof(me.s1));
				hp = fnv1a(hp, &me.s2, sizeof(me.s2));
				hp = hash_str(hp, me.text);
			}
		}
	}

	co.sigs[0] = p_charted ? 1ULL : 0ULL;
	co.sigs[1] = (uint64_t)p_pollution;
	co.sigs[2] = he;
	co.sigs[3] = ht;
	co.sigs[4] = hl;
	co.sigs[5] = hw;
	co.sigs[6] = hp;
	co.sigs[7] = ha;

	if (!had) {
		// Match map_layers.gd _on_chart initial baseline: old = [false, 0, empty, empty, empty, empty, empty].
		old_sigs[0] = 0ULL;
		old_sigs[1] = 0ULL;
		old_sigs[2] = 14695981039346656037ULL;
		old_sigs[3] = 14695981039346656037ULL;
		old_sigs[4] = 14695981039346656037ULL;
		old_sigs[5] = 14695981039346656037ULL;
		old_sigs[6] = 14695981039346656037ULL;
		old_sigs[7] = 14695981039346656037ULL;
	}

	int mask = 0;
	if (co.sigs[0] != old_sigs[0] || co.sigs[1] != old_sigs[1]) {
		mask |= 1;  // shade
	}
	if (co.sigs[2] != old_sigs[2]) {
		mask |= 2;  // electric
	}
	if (co.sigs[3] != old_sigs[3]) {
		mask |= 4;  // turret
	}
	if (co.sigs[4] != old_sigs[4]) {
		mask |= 8;  // logistic / construction
	}
	if (co.sigs[5] != old_sigs[5]) {
		mask |= 16;  // wires
	}
	if (co.sigs[6] != old_sigs[6]) {
		mask |= 32;  // marks
	}
	if (co.sigs[7] != old_sigs[7]) {
		mask |= 64;  // artillery ranges
	}

	overlay_chunks[k] = std::move(co);
	return mask;
}

bool MapLayersNative::has_chunk(Vector2i p_chunk) const {
	return overlay_chunks.find(key_of(p_chunk.x, p_chunk.y)) != overlay_chunks.end();
}

int MapLayersNative::overlay_chunk_count() const {
	return (int)overlay_chunks.size();
}

int MapLayersNative::charted_chunk_count() const {
	return (int)charted_set.size();
}

void MapLayersNative::gather_chunks_in_view(const Rect2 &p_view, std::vector<const ChunkOverlays *> &p_out) const {
	p_out.clear();
	if (overlay_chunks.empty()) {
		return;
	}
	const int lx = (int)std::floor(p_view.position.x / TILE_CHUNK) - 1;
	const int ly = (int)std::floor(p_view.position.y / TILE_CHUNK) - 1;
	const int hx = (int)std::floor((p_view.position.x + p_view.size.x) / TILE_CHUNK) + 1;
	const int hy = (int)std::floor((p_view.position.y + p_view.size.y) / TILE_CHUNK) + 1;
	const int64_t area_chunks = (int64_t)(hx - lx + 1) * (int64_t)(hy - ly + 1);
	if (area_chunks > 0 && area_chunks <= (int64_t)overlay_chunks.size()) {
		p_out.reserve((size_t)std::min<int64_t>(area_chunks, (int64_t)overlay_chunks.size()));
		for (int cy = ly; cy <= hy; cy++) {
			for (int cx = lx; cx <= hx; cx++) {
				auto it = overlay_chunks.find(key_of(cx, cy));
				if (it != overlay_chunks.end()) {
					p_out.push_back(&it->second);
				}
			}
		}
	} else {
		const float ax0 = p_view.position.x / (float)TILE_CHUNK - 1.0f;
		const float ay0 = p_view.position.y / (float)TILE_CHUNK - 1.0f;
		const float ax1 = ax0 + p_view.size.x / (float)TILE_CHUNK + 2.0f;
		const float ay1 = ay0 + p_view.size.y / (float)TILE_CHUNK + 2.0f;
		for (const auto &kv : overlay_chunks) {
			const float fx = (float)kv.second.x;
			const float fy = (float)kv.second.y;
			if (fx >= ax0 && fy >= ay0 && fx < ax1 && fy < ay1) {
				p_out.push_back(&kv.second);
			}
		}
	}
}

static inline bool rect_has_pt(const Rect2 &p_r, float p_x, float p_y) {
	return p_x >= p_r.position.x && p_y >= p_r.position.y
			&& p_x < p_r.position.x + p_r.size.x && p_y < p_r.position.y + p_r.size.y;
}

PackedFloat32Array MapLayersNative::query_electric_rects(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
		Vector2 p_screen_size) const {
	PackedFloat32Array out;
	const Rect2 view(p_centre - p_half_view, p_half_view * 2.0f);
	std::vector<const ChunkOverlays *> chunks;
	gather_chunks_in_view(view, chunks);
	std::vector<float> tmp;
	const float mid_x = p_screen_size.x * 0.5f;
	const float mid_y = p_screen_size.y * 0.5f;
	const float cx = p_centre.x;
	const float cy = p_centre.y;
	const float sc = (float)p_scale_px;
	for (const ChunkOverlays *co : chunks) {
		const std::vector<float> &v = co->e_pts;
		for (size_t i = 0; i + 2 < v.size(); i += 3) {
			if (!rect_has_pt(view, v[i], v[i + 1])) {
				continue;
			}
			const float px = mid_x + (v[i] - cx) * sc;
			const float py = mid_y + (v[i + 1] - cy) * sc;
			const float half = v[i + 2] * sc;
			tmp.push_back(px - half);
			tmp.push_back(py - half);
			tmp.push_back(half * 2.0f);
			tmp.push_back(half * 2.0f);
		}
	}
	if (!tmp.empty()) {
		out.resize((int64_t)tmp.size());
		std::memcpy(out.ptrw(), tmp.data(), tmp.size() * sizeof(float));
	}
	return out;
}

PackedFloat32Array MapLayersNative::query_turret_circles(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
		Vector2 p_screen_size) const {
	PackedFloat32Array out;
	const Rect2 view(p_centre - p_half_view, p_half_view * 2.0f);
	std::vector<const ChunkOverlays *> chunks;
	gather_chunks_in_view(view, chunks);
	std::vector<float> tmp;
	const float mid_x = p_screen_size.x * 0.5f;
	const float mid_y = p_screen_size.y * 0.5f;
	const float cx = p_centre.x;
	const float cy = p_centre.y;
	const float sc = (float)p_scale_px;
	for (const ChunkOverlays *co : chunks) {
		const std::vector<float> &v = co->t_pts;
		for (size_t i = 0; i + 2 < v.size(); i += 3) {
			if (!rect_has_pt(view, v[i], v[i + 1])) {
				continue;
			}
			tmp.push_back(mid_x + (v[i] - cx) * sc);
			tmp.push_back(mid_y + (v[i + 1] - cy) * sc);
			tmp.push_back(v[i + 2] * sc);
		}
	}
	if (!tmp.empty()) {
		out.resize((int64_t)tmp.size());
		std::memcpy(out.ptrw(), tmp.data(), tmp.size() * sizeof(float));
	}
	return out;
}

PackedFloat32Array MapLayersNative::query_artillery_circles(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
		Vector2 p_screen_size) const {
	PackedFloat32Array out;
	const float sc = (float)p_scale_px;
	// The turrets are often far outside the view their range crosses: every chunk is looked in.
	for (const auto &kv : overlay_chunks) {
		const std::vector<float> &v = kv.second.a_pts;
		for (size_t i = 0; i + 2 < v.size(); i += 3) {
			const float dx = std::fabs(v[i] - p_centre.x);
			const float dy = std::fabs(v[i + 1] - p_centre.y);
			const float r = v[i + 2];
			const float near_x = std::max(0.0f, dx - p_half_view.x);
			const float near_y = std::max(0.0f, dy - p_half_view.y);
			const float far_x = dx + p_half_view.x;
			const float far_y = dy + p_half_view.y;
			if (near_x * near_x + near_y * near_y > r * r || far_x * far_x + far_y * far_y < r * r) {
				continue;
			}
			out.push_back(p_screen_size.x * 0.5f + (v[i] - p_centre.x) * sc);
			out.push_back(p_screen_size.y * 0.5f + (v[i + 1] - p_centre.y) * sc);
			out.push_back(r * sc);
		}
	}
	return out;
}

PackedVector2Array MapLayersNative::query_wire_lines(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
		Vector2 p_screen_size) const {
	PackedVector2Array out;
	const Rect2 view(p_centre - p_half_view, p_half_view * 2.0f);
	std::vector<const ChunkOverlays *> chunks;
	gather_chunks_in_view(view, chunks);
	std::vector<Vector2> tmp;
	const float mid_x = p_screen_size.x * 0.5f;
	const float mid_y = p_screen_size.y * 0.5f;
	const float cx = p_centre.x;
	const float cy = p_centre.y;
	const float sc = (float)p_scale_px;
	for (const ChunkOverlays *co : chunks) {
		const std::vector<float> &v = co->w_segs;
		for (size_t i = 0; i + 3 < v.size(); i += 4) {
			if (!rect_has_pt(view, v[i], v[i + 1])) {
				continue;
			}
			tmp.push_back(Vector2(mid_x + (v[i] - cx) * sc, mid_y + (v[i + 1] - cy) * sc));
			tmp.push_back(Vector2(mid_x + (v[i + 2] - cx) * sc, mid_y + (v[i + 3] - cy) * sc));
		}
	}
	if (!tmp.empty()) {
		out.resize((int64_t)tmp.size());
		std::memcpy(out.ptrw(), tmp.data(), tmp.size() * sizeof(Vector2));
	}
	return out;
}

PackedFloat32Array MapLayersNative::query_roboport_rects(const PackedInt32Array &p_ports, int p_kind_idx,
		Vector2 p_centre, Vector2 p_half_view, double p_scale_px, Vector2 p_screen_size, double p_margin) const {
	PackedFloat32Array out;
	const Rect2 view_plain(p_centre - p_half_view, p_half_view * 2.0f);
	const Vector2 half_margin = p_half_view + Vector2((float)p_margin, (float)p_margin);
	const Rect2 view_margin(p_centre - half_margin, half_margin * 2.0f);
	const float mid_x = p_screen_size.x * 0.5f;
	const float mid_y = p_screen_size.y * 0.5f;
	const float cx = p_centre.x;
	const float cy = p_centre.y;
	const float sc = (float)p_scale_px;
	const int k = (p_kind_idx == 2) ? 2 : 3;

	std::vector<float> tmp;
	std::unordered_set<int64_t> seen_ports;
	const int64_t n_ports = p_ports.size();
	const int32_t *pp = p_ports.ptr();
	seen_ports.reserve((size_t)(n_ports / 4) + 1);
	for (int64_t i = 0; i + 3 < n_ports; i += 4) {
		seen_ports.insert(key_of(pp[i], pp[i + 1]));
		const float r = (float)pp[i + k] / 256.0f;
		const float px = (float)pp[i] / 256.0f;
		const float py = (float)pp[i + 1] / 256.0f;
		const Rect2 sq(px - r, py - r, r * 2.0f, r * 2.0f);
		if (view_plain.intersects(sq)) {
			tmp.push_back(mid_x + (sq.position.x - cx) * sc);
			tmp.push_back(mid_y + (sq.position.y - cy) * sc);
			tmp.push_back(sq.size.x * sc);
			tmp.push_back(sq.size.y * sc);
		}
	}

	std::vector<const ChunkOverlays *> chunks;
	gather_chunks_in_view(view_margin, chunks);
	for (const ChunkOverlays *co : chunks) {
		const std::vector<float> &v = co->l_pts;
		for (size_t i = 0; i + 3 < v.size(); i += 4) {
			if (!rect_has_pt(view_margin, v[i], v[i + 1])) {
				continue;
			}
			const int32_t fx = (int32_t)std::llround((double)v[i] * 256.0);
			const int32_t fy = (int32_t)std::llround((double)v[i + 1] * 256.0);
			if (seen_ports.find(key_of(fx, fy)) != seen_ports.end()) {
				continue;
			}
			const float r = v[i + k];
			tmp.push_back(mid_x + (v[i] - r - cx) * sc);
			tmp.push_back(mid_y + (v[i + 1] - r - cy) * sc);
			tmp.push_back(r * 2.0f * sc);
			tmp.push_back(r * 2.0f * sc);
		}
	}
	if (!tmp.empty()) {
		out.resize((int64_t)tmp.size());
		std::memcpy(out.ptrw(), tmp.data(), tmp.size() * sizeof(float));
	}
	return out;
}

Array MapLayersNative::query_marks(Vector2 p_centre, Vector2 p_half_view, double p_scale_px, Vector2 p_screen_size,
		int p_want_mask) const {
	const Rect2 view(p_centre - p_half_view, p_half_view * 2.0f);
	std::vector<const ChunkOverlays *> chunks;
	gather_chunks_in_view(view, chunks);
	const float mid_x = p_screen_size.x * 0.5f;
	const float mid_y = p_screen_size.y * 0.5f;
	const float cx = p_centre.x;
	const float cy = p_centre.y;
	const float sc = (float)p_scale_px;

	PackedVector2Array robots_xy;
	PackedVector2Array signals_xy;
	PackedInt32Array signals_states;
	PackedVector2Array recipe_xy;
	PackedStringArray recipe_names;
	PackedVector2Array stop_xy;
	PackedStringArray stop_names;
	PackedInt32Array stop_states;

	const bool want_b = (p_want_mask & 1) != 0;
	const bool want_g = (p_want_mask & 2) != 0;
	const bool want_c = (p_want_mask & 4) != 0;
	const bool want_s = (p_want_mask & 8) != 0;

	for (const ChunkOverlays *co : chunks) {
		for (const MarkEntry &m : co->marks) {
			if (!rect_has_pt(view, m.x, m.y)) {
				continue;
			}
			const Vector2 sp(mid_x + (m.x - cx) * sc, mid_y + (m.y - cy) * sc);
			if (m.kind == 0 && want_b) {
				robots_xy.push_back(sp);
			} else if (m.kind == 1 && want_g) {
				signals_xy.push_back(sp);
				signals_states.push_back(m.s1);
				signals_states.push_back(m.s2);
			} else if (m.kind == 2 && want_c) {
				recipe_xy.push_back(sp);
				recipe_names.push_back(m.text);
			} else if (m.kind == 3 && want_s) {
				stop_xy.push_back(sp);
				stop_names.push_back(m.text);
				stop_states.push_back(m.s1);
			}
		}
	}

	Array out;
	out.push_back(robots_xy);
	out.push_back(signals_xy);
	out.push_back(signals_states);
	out.push_back(recipe_xy);
	out.push_back(recipe_names);
	out.push_back(stop_xy);
	out.push_back(stop_names);
	out.push_back(stop_states);
	return out;
}

PackedFloat32Array MapLayersNative::query_pollution_rects(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
		Vector2 p_screen_size, double p_pollution_full) const {
	PackedFloat32Array out;
	const Rect2 view(p_centre - p_half_view, p_half_view * 2.0f);
	const float mid_x = p_screen_size.x * 0.5f;
	const float mid_y = p_screen_size.y * 0.5f;
	const float cx = p_centre.x;
	const float cy = p_centre.y;
	const float sc = (float)p_scale_px;
	const float tile_sz = 32.0f * sc;
	const double log_denom = std::log(1.0 + p_pollution_full);

	std::vector<float> tmp;
	for (const auto &kv : overlay_chunks) {
		const ChunkOverlays &co = kv.second;
		if (co.pollution <= 0) {
			continue;
		}
		const Rect2 area((float)co.x * 32.0f, (float)co.y * 32.0f, 32.0f, 32.0f);
		if (!view.intersects(area)) {
			continue;
		}
		const double ratio = std::log(1.0 + (double)co.pollution) / log_denom;
		const float alpha = (float)(std::min(std::max(ratio, 0.05), 1.0) * 0.6);
		tmp.push_back(mid_x + (area.position.x - cx) * sc);
		tmp.push_back(mid_y + (area.position.y - cy) * sc);
		tmp.push_back(tile_sz);
		tmp.push_back(tile_sz);
		tmp.push_back(alpha);
	}
	if (!tmp.empty()) {
		out.resize((int64_t)tmp.size());
		std::memcpy(out.ptrw(), tmp.data(), tmp.size() * sizeof(float));
	}
	return out;
}

// --- MapLayers: fog / coverage hashing & unseen runs ---

int64_t MapLayersNative::near_coverage_sig(Vector2 p_char_at, double p_radius) const {
	const int lox = (int)std::floor((p_char_at.x - p_radius) / 32.0) - 1;
	const int loy = (int)std::floor((p_char_at.y - p_radius) / 32.0) - 1;
	const int hix = (int)std::floor((p_char_at.x + p_radius) / 32.0) + 1;
	const int hiy = (int)std::floor((p_char_at.y + p_radius) / 32.0) + 1;
	const double r2 = p_radius * p_radius;
	uint64_t h = 14695981039346656037ULL;
	for (int cy = loy; cy <= hiy; cy++) {
		for (int cx = lox; cx <= hix; cx++) {
			const double dx = ((double)cx * 32.0 + 16.0) - (double)p_char_at.x;
			const double dy = ((double)cy * 32.0 + 16.0) - (double)p_char_at.y;
			if (dx * dx + dy * dy <= r2) {
				h = fnv1a(h, &cx, sizeof(cx));
				h = fnv1a(h, &cy, sizeof(cy));
			}
		}
	}
	return (int64_t)h;
}

int64_t MapLayersNative::coverage_sig(const Array &p_coverage, bool p_known, int p_si) const {
	uint64_t h = 14695981039346656037ULL;
	const uint8_t kn = p_known ? 1 : 0;
	h = fnv1a(h, &kn, sizeof(kn));
	h = fnv1a(h, &p_si, sizeof(p_si));
	const int64_t n = p_coverage.size();
	h = fnv1a(h, &n, sizeof(n));
	for (int64_t i = 0; i < n; i++) {
		const Rect2i r = p_coverage[i];
		const int32_t vals[4] = { r.position.x, r.position.y, r.size.x, r.size.y };
		h = fnv1a(h, vals, sizeof(vals));
	}
	return (int64_t)h;
}

void MapLayersNative::set_coverage(const Array &p_coverage, bool p_known, bool p_all,
		const PackedInt32Array &p_roboports_l) {
	cov_known = p_known;
	cov_all = p_all;
	cov_rects.clear();
	const int64_t n = p_coverage.size();
	cov_rects.reserve((size_t)n * 4);
	for (int64_t i = 0; i < n; i++) {
		const Rect2i r = p_coverage[i];
		cov_rects.push_back(r.position.x);
		cov_rects.push_back(r.position.y);
		cov_rects.push_back(r.size.x);
		cov_rects.push_back(r.size.y);
	}
	roboport_chunks.clear();
	const int64_t np = p_roboports_l.size();
	const int32_t *pp = p_roboports_l.ptr();
	for (int64_t i = 0; i + 3 < np; i += 4) {
		const double x = (double)pp[i] / 256.0;
		const double y = (double)pp[i + 1] / 256.0;
		const double r = (double)pp[i + 3] / 256.0;
		const int x0 = (int)std::ceil((x - r - 16.0) / 32.0);
		const int x1 = (int)std::floor((x + r - 16.0) / 32.0);
		const int y0 = (int)std::ceil((y - r - 16.0) / 32.0);
		const int y1 = (int)std::floor((y + r - 16.0) / 32.0);
		// A very wide area (a mod's radius) is kept as one rect, not chunk by chunk.
		if (x1 >= x0 && y1 >= y0 && (x1 - x0 > 64 || y1 - y0 > 64)) {
			cov_rects.push_back(x0);
			cov_rects.push_back(y0);
			cov_rects.push_back(x1 - x0 + 1);
			cov_rects.push_back(y1 - y0 + 1);
			continue;
		}
		for (int cx = x0; cx <= x1; cx++) {
			for (int cy = y0; cy <= y1; cy++) {
				roboport_chunks.insert(key_of(cx, cy));
			}
		}
	}
}

PackedInt32Array MapLayersNative::compute_unseen_runs(Vector2i p_first, Vector2i p_last, Vector2 p_char_at,
		bool p_check_char, double p_char_radius, bool p_merge_runs) const {
	PackedInt32Array out;
	if (!cov_known || cov_all || charted_set.empty()) {
		return out;
	}
	const int64_t w = (int64_t)p_last.x - (int64_t)p_first.x + 1;
	const int64_t h = (int64_t)p_last.y - (int64_t)p_first.y + 1;
	if (w <= 0 || h <= 0) {
		return out;
	}
	const double cr2 = p_char_radius * p_char_radius;
	auto is_covered = [&](int cx, int cy) -> bool {
		if (p_check_char) {
			const double dx = ((double)cx * 32.0 + 16.0) - (double)p_char_at.x;
			const double dy = ((double)cy * 32.0 + 16.0) - (double)p_char_at.y;
			if (dx * dx + dy * dy <= cr2) {
				return true;
			}
		}
		if (roboport_chunks.find(key_of(cx, cy)) != roboport_chunks.end()) {
			return true;
		}
		for (size_t i = 0; i + 3 < cov_rects.size(); i += 4) {
			const int32_t rx = cov_rects[i];
			const int32_t ry = cov_rects[i + 1];
			if (cx >= rx && cy >= ry && cx < rx + cov_rects[i + 2] && cy < ry + cov_rects[i + 3]) {
				return true;
			}
		}
		return false;
	};

	std::vector<int32_t> runs;
	if ((int64_t)charted_set.size() < w * h) {
		std::vector<std::pair<int, int>> pts;
		for (int64_t k : charted_set) {
			const int cx = (int)(k >> 32);
			const int cy = (int)(int32_t)(uint32_t)k;
			if (cx >= p_first.x && cx <= p_last.x && cy >= p_first.y && cy <= p_last.y && !is_covered(cx, cy)) {
				pts.push_back({ cy, cx });
			}
		}
		std::sort(pts.begin(), pts.end());
		size_t i = 0;
		while (i < pts.size()) {
			const int cy = pts[i].first;
			const int start_x = pts[i].second;
			int len = 1;
			if (p_merge_runs) {
				while (i + (size_t)len < pts.size() && pts[i + (size_t)len].first == cy
						&& pts[i + (size_t)len].second == start_x + len) {
					len++;
				}
			}
			runs.push_back(start_x);
			runs.push_back(cy);
			runs.push_back(len);
			i += (size_t)len;
		}
	} else {
		for (int cy = p_first.y; cy <= p_last.y; cy++) {
			int cx = p_first.x;
			while (cx <= p_last.x) {
				if (charted_set.find(key_of(cx, cy)) == charted_set.end() || is_covered(cx, cy)) {
					cx++;
					continue;
				}
				const int start_x = cx;
				int len = 1;
				if (p_merge_runs) {
					while (cx + len <= p_last.x && charted_set.find(key_of(cx + len, cy)) != charted_set.end()
							&& !is_covered(cx + len, cy)) {
						len++;
					}
				}
				runs.push_back(start_x);
				runs.push_back(cy);
				runs.push_back(len);
				cx += len;
			}
		}
	}
	if (!runs.empty()) {
		out.resize((int64_t)runs.size());
		std::memcpy(out.ptrw(), runs.data(), runs.size() * sizeof(int32_t));
	}
	return out;
}

// --- MapLayers: territory & train geometry batching ---

Array MapLayersNative::build_territory_mesh(const PackedInt32Array &p_chunks_xy, const PackedVector2Array &p_edges,
		double p_band, bool p_striped) const {
	const int64_t n_chunks = p_chunks_xy.size() / 2;
	const int64_t n_edges = p_edges.size() / 2;
	const int64_t quads = n_chunks + n_edges;
	PackedVector2Array verts;
	PackedVector2Array uvs;
	PackedColorArray colors;
	PackedInt32Array indices;
	if (quads <= 0) {
		Array out;
		out.resize(Mesh::ARRAY_MAX);
		out[Mesh::ARRAY_VERTEX] = verts;
		out[Mesh::ARRAY_TEX_UV] = uvs;
		out[Mesh::ARRAY_COLOR] = colors;
		out[Mesh::ARRAY_INDEX] = indices;
		return out;
	}

	verts.resize(quads * 4);
	uvs.resize(quads * 4);
	colors.resize(quads * 4);
	indices.resize(quads * 6);

	Vector2 *vw = verts.ptrw();
	Vector2 *uw = uvs.ptrw();
	Color *cw = colors.ptrw();
	int32_t *iw = indices.ptrw();

	const int32_t *cxy = p_chunks_xy.ptr();
	int64_t vi = 0;
	for (int64_t i = 0; i < n_chunks; i++) {
		const float x = (float)cxy[i * 2] * 32.0f;
		const float y = (float)cxy[i * 2 + 1] * 32.0f;
		const Vector2 q0(x, y);
		const Vector2 q1(x + 32.0f, y);
		const Vector2 q2(x + 32.0f, y + 32.0f);
		const Vector2 q3(x, y + 32.0f);
		vw[vi] = q0;
		uw[vi] = Vector2(q0.x + q0.y, 0.0f);
		vw[vi + 1] = q1;
		uw[vi + 1] = Vector2(q1.x + q1.y, 0.0f);
		vw[vi + 2] = q2;
		uw[vi + 2] = Vector2(q2.x + q2.y, 0.0f);
		vw[vi + 3] = q3;
		uw[vi + 3] = Vector2(q3.x + q3.y, 0.0f);
		vi += 4;
	}

	const Vector2 *ep = p_edges.ptr();
	const float kind = p_striped ? 1.0f : 2.0f;
	const float band = (float)p_band;
	for (int64_t i = 0; i < n_edges; i++) {
		const Vector2 a = ep[i * 2];
		const Vector2 b = ep[i * 2 + 1];
		float rx = 0.0f, ry = 0.0f, rw = 0.0f, rh = 0.0f;
		if (p_striped) {
			rx = std::min(a.x, b.x) - band;
			ry = std::min(a.y, b.y) - band;
			rw = std::abs(b.x - a.x) + band * 2.0f;
			rh = std::abs(b.y - a.y) + band * 2.0f;
		} else if (std::abs(a.x - b.x) < 1e-5f) {
			rx = a.x - band;
			ry = std::min(a.y, b.y);
			rw = band * 2.0f;
			rh = std::abs(b.y - a.y);
		} else {
			rx = std::min(a.x, b.x);
			ry = a.y - band;
			rw = std::abs(b.x - a.x);
			rh = band * 2.0f;
		}
		const Vector2 q0(rx, ry);
		const Vector2 q1(rx + rw, ry);
		const Vector2 q2(rx + rw, ry + rh);
		const Vector2 q3(rx, ry + rh);
		vw[vi] = q0;
		uw[vi] = Vector2(q0.x + q0.y, kind);
		vw[vi + 1] = q1;
		uw[vi + 1] = Vector2(q1.x + q1.y, kind);
		vw[vi + 2] = q2;
		uw[vi + 2] = Vector2(q2.x + q2.y, kind);
		vw[vi + 3] = q3;
		uw[vi + 3] = Vector2(q3.x + q3.y, kind);
		vi += 4;
	}

	const Color white(1.0f, 1.0f, 1.0f, 1.0f);
	for (int64_t i = 0; i < quads * 4; i++) {
		cw[i] = white;
	}
	for (int64_t q = 0; q < quads; q++) {
		const int32_t v = (int32_t)(q * 4);
		iw[q * 6 + 0] = v;
		iw[q * 6 + 1] = v + 1;
		iw[q * 6 + 2] = v + 2;
		iw[q * 6 + 3] = v;
		iw[q * 6 + 4] = v + 2;
		iw[q * 6 + 5] = v + 3;
	}

	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = verts;
	arrays[Mesh::ARRAY_TEX_UV] = uvs;
	arrays[Mesh::ARRAY_COLOR] = colors;
	arrays[Mesh::ARRAY_INDEX] = indices;
	return arrays;
}

int MapLayersNative::count_territory_chunks_in_view(const PackedInt32Array &p_chunks_xy, Rect2 p_view) const {
	const int64_t n = p_chunks_xy.size() / 2;
	const int32_t *cxy = p_chunks_xy.ptr();
	int count = 0;
	for (int64_t i = 0; i < n; i++) {
		const Rect2 area((float)cxy[i * 2] * 32.0f, (float)cxy[i * 2 + 1] * 32.0f, 32.0f, 32.0f);
		if (p_view.intersects(area)) {
			count++;
		}
	}
	return count;
}

int MapLayersNative::count_territory_edges_in_view(const PackedVector2Array &p_edges, Rect2 p_view) const {
	const int64_t n = p_edges.size() / 2;
	const Vector2 *ep = p_edges.ptr();
	int count = 0;
	for (int64_t i = 0; i < n; i++) {
		if (rect_has_pt(p_view, ep[i * 2].x, ep[i * 2].y)
				|| rect_has_pt(p_view, ep[i * 2 + 1].x, ep[i * 2 + 1].y)) {
			count++;
		}
	}
	return count;
}

PackedFloat32Array MapLayersNative::batch_trains(const PackedInt32Array &p_cars, Vector2 p_centre, Vector2 p_half_view,
		double p_scale_px, Vector2 p_screen_size) const {
	PackedFloat32Array out;
	const int64_t n = p_cars.size();
	if (n < 6) {
		return out;
	}
	const Rect2 view(p_centre - p_half_view, p_half_view * 2.0f);
	const float mid_x = p_screen_size.x * 0.5f;
	const float mid_y = p_screen_size.y * 0.5f;
	const float cx = p_centre.x;
	const float cy = p_centre.y;
	const float sc = (float)p_scale_px;
	constexpr float tau = 6.28318530717958647692f;
	const int32_t *cp = p_cars.ptr();
	std::vector<float> tmp;
	for (int64_t i = 0; i + 5 < n; i += 6) {
		const float ax = (float)cp[i] / 256.0f;
		const float ay = (float)cp[i + 1] / 256.0f;
		if (!rect_has_pt(view, ax, ay)) {
			continue;
		}
		const float length = std::max((float)cp[i + 3] / 256.0f * sc, 4.0f);
		const float width = std::max((float)cp[i + 4] / 256.0f * sc, 2.0f);
		const int32_t c = cp[i + 5];
		tmp.push_back(mid_x + (ax - cx) * sc);
		tmp.push_back(mid_y + (ay - cy) * sc);
		tmp.push_back((float)cp[i + 2] / 1000.0f * tau);
		tmp.push_back(width);
		tmp.push_back(length);
		tmp.push_back((float)((c >> 16) & 255) / 255.0f);
		tmp.push_back((float)((c >> 8) & 255) / 255.0f);
		tmp.push_back((float)(c & 255) / 255.0f);
	}
	if (!tmp.empty()) {
		out.resize((int64_t)tmp.size());
		std::memcpy(out.ptrw(), tmp.data(), tmp.size() * sizeof(float));
	}
	return out;
}

// --- MapCache: chart RGB/RGBA8 page blitting & stale/trim ---

PackedByteArray MapLayersNative::blit_chart_to_page(PackedByteArray p_page_buf, int p_page_px,
		const PackedByteArray &p_src_data, int p_src_w, int p_src_h, int p_src_fmt, int p_dst_chunk_x,
		int p_dst_chunk_y, int p_chunk_px) const {
	if (p_page_px <= 0 || p_chunk_px <= 0 || p_src_w <= 0 || p_src_h <= 0) {
		return p_page_buf;
	}
	const int64_t want_bytes = (int64_t)p_page_px * (int64_t)p_page_px * 4;
	if (p_page_buf.size() != want_bytes) {
		p_page_buf.resize(want_bytes);
		std::memset(p_page_buf.ptrw(), 0, (size_t)want_bytes);
	}
	const int dst_ox = p_dst_chunk_x * p_chunk_px;
	const int dst_oy = p_dst_chunk_y * p_chunk_px;
	if (dst_ox < 0 || dst_oy < 0 || dst_ox + p_chunk_px > p_page_px || dst_oy + p_chunk_px > p_page_px) {
		return p_page_buf;
	}
	const uint8_t *src = p_src_data.ptr();
	const int64_t src_sz = p_src_data.size();
	uint8_t *dst = p_page_buf.ptrw();

	if (p_src_fmt == Image::FORMAT_RGBA8 && src_sz >= (int64_t)p_src_w * p_src_h * 4) {
		if (p_src_w == p_chunk_px && p_src_h == p_chunk_px) {
			const size_t row_bytes = (size_t)p_chunk_px * 4;
			for (int dy = 0; dy < p_chunk_px; dy++) {
				std::memcpy(dst + ((int64_t)(dst_oy + dy) * p_page_px + dst_ox) * 4,
						src + (int64_t)dy * p_src_w * 4, row_bytes);
			}
			return p_page_buf;
		}
		for (int dy = 0; dy < p_chunk_px; dy++) {
			const int sy = (dy * p_src_h) / p_chunk_px;
			uint8_t *drow = dst + ((int64_t)(dst_oy + dy) * p_page_px + dst_ox) * 4;
			const uint8_t *srow = src + (int64_t)sy * p_src_w * 4;
			for (int dx = 0; dx < p_chunk_px; dx++) {
				const int sx = (dx * p_src_w) / p_chunk_px;
				std::memcpy(drow + dx * 4, srow + sx * 4, 4);
			}
		}
		return p_page_buf;
	}

	if (p_src_fmt == Image::FORMAT_RGB8 && src_sz >= (int64_t)p_src_w * p_src_h * 3) {
		for (int dy = 0; dy < p_chunk_px; dy++) {
			const int sy = (dy * p_src_h) / p_chunk_px;
			uint8_t *drow = dst + ((int64_t)(dst_oy + dy) * p_page_px + dst_ox) * 4;
			const uint8_t *srow = src + (int64_t)sy * p_src_w * 3;
			for (int dx = 0; dx < p_chunk_px; dx++) {
				const int sx = (dx * p_src_w) / p_chunk_px;
				const uint8_t *sp = srow + sx * 3;
				uint8_t *dp = drow + dx * 4;
				dp[0] = sp[0];
				dp[1] = sp[1];
				dp[2] = sp[2];
				dp[3] = 255;
			}
		}
		return p_page_buf;
	}

	if (p_src_fmt == Image::FORMAT_L8 && src_sz >= (int64_t)p_src_w * p_src_h) {
		for (int dy = 0; dy < p_chunk_px; dy++) {
			const int sy = (dy * p_src_h) / p_chunk_px;
			uint8_t *drow = dst + ((int64_t)(dst_oy + dy) * p_page_px + dst_ox) * 4;
			const uint8_t *srow = src + (int64_t)sy * p_src_w;
			for (int dx = 0; dx < p_chunk_px; dx++) {
				const uint8_t v = srow[(dx * p_src_w) / p_chunk_px];
				uint8_t *dp = drow + dx * 4;
				dp[0] = v;
				dp[1] = v;
				dp[2] = v;
				dp[3] = 255;
			}
		}
		return p_page_buf;
	}

	if (p_src_fmt == Image::FORMAT_LA8 && src_sz >= (int64_t)p_src_w * p_src_h * 2) {
		for (int dy = 0; dy < p_chunk_px; dy++) {
			const int sy = (dy * p_src_h) / p_chunk_px;
			uint8_t *drow = dst + ((int64_t)(dst_oy + dy) * p_page_px + dst_ox) * 4;
			const uint8_t *srow = src + (int64_t)sy * p_src_w * 2;
			for (int dx = 0; dx < p_chunk_px; dx++) {
				const uint8_t *sp = srow + ((dx * p_src_w) / p_chunk_px) * 2;
				uint8_t *dp = drow + dx * 4;
				dp[0] = sp[0];
				dp[1] = sp[0];
				dp[2] = sp[0];
				dp[3] = sp[1];
			}
		}
		return p_page_buf;
	}

	return p_page_buf;
}

PackedByteArray MapLayersNative::chart_rgb_to_rgba(int p_n, const Array &p_pal, const Array &p_px, int p_dst_px) const {
	PackedByteArray out;
	if (p_n <= 0 || p_n > 1024 || p_dst_px <= 0 || p_px.size() != (int64_t)p_n * (int64_t)p_n) {
		return out;
	}
	const int64_t pal_n = p_pal.size();
	std::vector<uint8_t> colours((size_t)pal_n * 4, 0);
	for (int64_t k = 0; k < pal_n; k++) {
		const Variant &entry = p_pal[k];
		if (entry.get_type() != Variant::ARRAY) {
			continue;
		}
		Array c = entry;
		if (c.size() >= 3) {
			int64_t r = 0, g = 0, b = 0;
			if (!var_to_i64(c[0], r) || !var_to_i64(c[1], g) || !var_to_i64(c[2], b)) {
				return out;
			}
			colours[(size_t)k * 4 + 0] = (uint8_t)r;
			colours[(size_t)k * 4 + 1] = (uint8_t)g;
			colours[(size_t)k * 4 + 2] = (uint8_t)b;
			colours[(size_t)k * 4 + 3] = 255;
		}
	}
	std::vector<int32_t> idx((size_t)p_n * (size_t)p_n, -1);
	for (int64_t i = 0; i < (int64_t)p_n * (int64_t)p_n; i++) {
		int64_t k = -1;
		if (!var_to_i64(p_px[i], k)) {
			return out;
		}
		if (k >= 0 && k < pal_n && colours[(size_t)k * 4 + 3] == 255) {
			idx[(size_t)i] = (int32_t)k;
		}
	}
	out.resize((int64_t)p_dst_px * (int64_t)p_dst_px * 4);
	uint8_t *w = out.ptrw();
	for (int dy = 0; dy < p_dst_px; dy++) {
		const int sy = (dy * p_n) / p_dst_px;
		for (int dx = 0; dx < p_dst_px; dx++) {
			const int sx = (dx * p_n) / p_dst_px;
			const int32_t k = idx[(size_t)sy * (size_t)p_n + (size_t)sx];
			uint8_t *dp = w + ((int64_t)dy * p_dst_px + dx) * 4;
			if (k >= 0) {
				std::memcpy(dp, &colours[(size_t)k * 4], 4);
			} else {
				dp[0] = 0;
				dp[1] = 0;
				dp[2] = 0;
				dp[3] = 255;
			}
		}
	}
	return out;
}

void MapLayersNative::cache_reset() {
	cache_charted.clear();
	cache_uncharted.clear();
}

void MapLayersNative::cache_set_charted(Vector2i p_c, double p_time) {
	const int64_t k = key_of(p_c.x, p_c.y);
	cache_uncharted.erase(k);
	cache_charted[k] = p_time;
}

void MapLayersNative::cache_set_uncharted(Vector2i p_c) {
	const int64_t k = key_of(p_c.x, p_c.y);
	if (cache_charted.find(k) == cache_charted.end()) {
		cache_uncharted.insert(k);
	}
}

void MapLayersNative::cache_sync_state(const Dictionary &p_charted, const Dictionary &p_uncharted) {
	cache_charted.clear();
	cache_uncharted.clear();
	Array ck = p_charted.keys();
	for (int64_t i = 0; i < ck.size(); i++) {
		const Vector2i c = ck[i];
		cache_charted[key_of(c.x, c.y)] = (double)p_charted[ck[i]];
	}
	Array uk = p_uncharted.keys();
	for (int64_t i = 0; i < uk.size(); i++) {
		const Vector2i c = uk[i];
		cache_uncharted.insert(key_of(c.x, c.y));
	}
}

Array MapLayersNative::stale_runs(Rect2i p_block, double p_since) const {
	Array out;
	Rect2i run;
	const int x0 = p_block.position.x;
	const int y0 = p_block.position.y;
	const int x1 = p_block.position.x + p_block.size.x;
	const int y1 = p_block.position.y + p_block.size.y;
	for (int y = y0; y < y1; y++) {
		int lo = x1;
		int hi = x0 - 1;
		for (int x = x0; x < x1; x++) {
			const int64_t k = key_of(x, y);
			if (cache_uncharted.find(k) != cache_uncharted.end()) {
				continue;
			}
			auto it = cache_charted.find(k);
			const double t = (it != cache_charted.end()) ? it->second : -1e9;
			if (t < p_since) {
				lo = std::min(lo, x);
				hi = std::max(hi, x);
			}
		}
		if (hi < lo) {
			if (run.has_area()) {
				out.push_back(run);
			}
			run = Rect2i();
		} else if (run.has_area() && run.position.x == lo && run.position.x + run.size.x == hi + 1) {
			run.size.y += 1;
		} else {
			if (run.has_area()) {
				out.push_back(run);
			}
			run = Rect2i(lo, y, hi - lo + 1, 1);
		}
	}
	if (run.has_area()) {
		out.push_back(run);
	}
	return out;
}

Rect2i MapLayersNative::trim_block(Rect2i p_block, int p_frontier) const {
	const int x0 = p_block.position.x;
	const int y0 = p_block.position.y;
	const int x1 = p_block.position.x + p_block.size.x;
	const int y1 = p_block.position.y + p_block.size.y;
	bool any = false;
	int lox = x1, loy = y1, hix = x0 - 1, hiy = y0 - 1;
	for (int y = y0; y < y1; y++) {
		for (int x = x0; x < x1; x++) {
			if (cache_uncharted.find(key_of(x, y)) == cache_uncharted.end()) {
				any = true;
				lox = std::min(lox, x);
				loy = std::min(loy, y);
				hix = std::max(hix, x);
				hiy = std::max(hiy, y);
			}
		}
	}
	if (!any) {
		return Rect2i();
	}
	Rect2i bounds(lox, loy, hix - lox + 1, hiy - loy + 1);
	return bounds.grow(p_frontier).intersection(p_block);
}

// --- UiModel: inventory slot diffing & craftable recount ---

Array MapLayersNative::slot_dicts_from_protocol(const Array &p_slots, int p_min_size) const {
	const int64_t n = p_slots.size();
	const int64_t out_n = std::max<int64_t>(n, p_min_size);
	Array out;
	out.resize(out_n);
	for (int64_t i = 0; i < n; i++) {
		const Variant &ev = p_slots[i];
		if (ev.get_type() == Variant::ARRAY) {
			Array entry = ev;
			if (entry.size() >= 2) {
				const String item = entry[0];
				const int64_t count = (int64_t)entry[1];
				if (!item.is_empty() && count > 0) {
					Dictionary d;
					d["item"] = item;
					d["count"] = count;
					if (entry.size() >= 3) {
						d["quality"] = (String)entry[2];
					}
					if (entry.size() >= 4 && (int64_t)entry[3] >= 0) {
						d["freshness"] = (double)(int64_t)entry[3] / 1000.0;
					}
					if (entry.size() >= 5) {
						d["durability"] = (double)(int64_t)entry[4] / 1000.0;
					}
					out[i] = d;
					continue;
				}
			}
		}
		out[i] = Dictionary();
	}
	for (int64_t i = n; i < out_n; i++) {
		out[i] = Dictionary();
	}
	return out;
}

namespace {
struct ItemQualKey {
	std::string item;
	std::string qual;
	bool operator==(const ItemQualKey &o) const { return item == o.item && qual == o.qual; }
};
struct ItemQualHash {
	size_t operator()(const ItemQualKey &k) const {
		uint64_t h = 14695981039346656037ULL;
		h = fnv1a(h, k.item.data(), k.item.size());
		const uint8_t sep = 9;
		h = fnv1a(h, &sep, 1);
		h = fnv1a(h, k.qual.data(), k.qual.size());
		return (size_t)h;
	}
};
} // namespace

Array MapLayersNative::diff_inventory_slots(const Array &p_old_slots, const Array &p_old_highlights,
		const Array &p_new_slots, bool p_track_highlights, int64_t p_now_msec) const {
	const int64_t n_new = p_new_slots.size();
	PackedInt64Array next_hl;
	next_hl.resize(n_new);
	int64_t *nhl = next_hl.ptrw();
	if (n_new > 0) {
		std::memset(nhl, 0, (size_t)n_new * sizeof(int64_t));
	}

	Dictionary counts;
	std::unordered_map<std::string, std::pair<String, int64_t>> total_counts;
	total_counts.reserve((size_t)n_new + 1);

	struct SlotInfo {
		bool valid = false;
		ItemQualKey key;
		int64_t count = 0;
	};
	std::vector<SlotInfo> new_info((size_t)n_new);
	for (int64_t i = 0; i < n_new; i++) {
		const Variant &sv = p_new_slots[i];
		if (sv.get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary d = sv;
		if (d.is_empty()) {
			continue;
		}
		const String item = d.get("item", String());
		const int64_t count = (int64_t)d.get("count", 0);
		std::string item_s = std_str(item);
		auto &tc = total_counts[item_s];
		if (tc.first.is_empty()) {
			tc.first = item;
		}
		tc.second += count;
		if (p_track_highlights) {
			String q = d.get("quality", String());
			if (q.is_empty()) {
				q = "normal";
			}
			new_info[(size_t)i] = { true, { std::move(item_s), std_str(q) }, count };
		}
	}
	for (const auto &kv : total_counts) {
		counts[kv.second.first] = kv.second.second;
	}

	if (p_track_highlights) {
		const int64_t n_old = p_old_slots.size();
		const int64_t n_hl = p_old_highlights.size();
		std::vector<SlotInfo> old_info((size_t)n_old);
		std::unordered_map<ItemQualKey, int64_t, ItemQualHash> before_totals;
		std::unordered_map<ItemQualKey, int64_t, ItemQualHash> old_active;
		for (int64_t i = 0; i < n_old; i++) {
			const Variant &ov = p_old_slots[i];
			if (ov.get_type() != Variant::DICTIONARY) {
				continue;
			}
			Dictionary od = ov;
			if (od.is_empty()) {
				continue;
			}
			const String item = od.get("item", String());
			String q = od.get("quality", String());
			if (q.is_empty()) {
				q = "normal";
			}
			const int64_t count = (int64_t)od.get("count", 0);
			ItemQualKey ik{ std_str(item), std_str(q) };
			before_totals[ik] += count;
			if (i < n_hl) {
				const int64_t hl = (int64_t)p_old_highlights[i];
				if (hl > p_now_msec) {
					auto it = old_active.find(ik);
					if (it == old_active.end() || hl > it->second) {
						old_active[ik] = hl;
					}
				}
			}
			old_info[(size_t)i] = { true, std::move(ik), count };
		}

		std::unordered_map<ItemQualKey, int64_t, ItemQualHash> after_totals;
		for (int64_t i = 0; i < n_new; i++) {
			if (new_info[(size_t)i].valid) {
				after_totals[new_info[(size_t)i].key] += new_info[(size_t)i].count;
			}
		}

		const int64_t expire = p_now_msec + 1000;
		for (int64_t i = 0; i < n_new; i++) {
			const SlotInfo &ns = new_info[(size_t)i];
			if (!ns.valid) {
				nhl[i] = 0;
				continue;
			}
			const int64_t aft = after_totals[ns.key];
			auto bit = before_totals.find(ns.key);
			const int64_t bef = (bit != before_totals.end()) ? bit->second : 0;
			const bool inc = aft > bef;
			const bool same_pos = (i < n_old && old_info[(size_t)i].valid && old_info[(size_t)i].key == ns.key);
			const int64_t old_c = same_pos ? old_info[(size_t)i].count : 0;
			int64_t old_exp = 0;
			if (same_pos && i < n_hl) {
				const int64_t hl = (int64_t)p_old_highlights[i];
				if (hl > p_now_msec) {
					old_exp = hl;
				}
			}
			if (inc) {
				nhl[i] = (!same_pos || ns.count > old_c) ? expire : old_exp;
			} else if (same_pos && ns.count == old_c) {
				nhl[i] = old_exp;
			} else {
				auto ait = old_active.find(ns.key);
				nhl[i] = (ait != old_active.end()) ? ait->second : 0;
			}
		}
	}

	Array out;
	out.push_back(counts);
	out.push_back(next_hl);
	return out;
}

void MapLayersNative::set_recipes_table(const Array &p_recipes) {
	compiled_recipes.clear();
	recipe_items.clear();
	std::unordered_map<std::string, int32_t> item_ids;
	const int64_t nr = p_recipes.size();
	compiled_recipes.resize((size_t)nr);
	for (int64_t i = 0; i < nr; i++) {
		CompiledRecipe &cr = compiled_recipes[(size_t)i];
		const Variant &rv = p_recipes[i];
		if (rv.get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary r = rv;
		cr.hand = (bool)r.get("hand", true);
		cr.server_craftable = (int32_t)(int64_t)r.get("server_craftable", -1);
		cr.last_craftable = -999999;
		const Variant &iv = r.get("ingredients", Array());
		Array ings = (iv.get_type() == Variant::ARRAY) ? (Array)iv : Array();
		cr.empty_ing = ings.is_empty();
		for (int64_t j = 0; j < ings.size(); j++) {
			const Variant &ev = ings[j];
			if (ev.get_type() != Variant::ARRAY) {
				continue;
			}
			Array ing = ev;
			if (ing.size() >= 2) {
				const int64_t need = (int64_t)ing[1];
				if (need > 0) {
					const String iname = ing[0];
					const std::string key = std_str(iname);
					auto it = item_ids.find(key);
					int32_t iid = -1;
					if (it == item_ids.end()) {
						iid = (int32_t)recipe_items.size();
						recipe_items.push_back(iname);
						item_ids[key] = iid;
					} else {
						iid = it->second;
					}
					cr.ings.push_back({ iid, (int32_t)std::min<int64_t>(need, INT32_MAX) });
				}
			}
		}
	}
}

PackedInt32Array MapLayersNative::compute_craftable_counts(const Dictionary &p_counts, int p_no_limit) const {
	std::vector<int64_t> have(recipe_items.size(), 0);
	for (size_t i = 0; i < recipe_items.size(); i++) {
		const Variant v = p_counts.get(recipe_items[i], 0);
		have[i] = (int64_t)v;
	}
	PackedInt32Array out;
	out.resize((int64_t)compiled_recipes.size());
	int32_t *w = out.ptrw();
	for (size_t ri = 0; ri < compiled_recipes.size(); ri++) {
		const CompiledRecipe &cr = compiled_recipes[ri];
		if (!cr.hand) {
			w[ri] = 0;
			continue;
		}
		if (cr.server_craftable >= 0 || cr.empty_ing) {
			w[ri] = cr.server_craftable;
			continue;
		}
		int64_t n = p_no_limit;
		for (const auto &pr : cr.ings) {
			const int64_t c = have[(size_t)pr.first] / (int64_t)pr.second;
			if (c < n) {
				n = c;
			}
		}
		w[ri] = (n != p_no_limit) ? (int32_t)n : -1;
	}
	return out;
}

int MapLayersNative::recount_craftable(const Array &p_recipes, const Dictionary &p_counts, int p_no_limit) {
	if (p_recipes.size() != (int64_t)compiled_recipes.size()) {
		set_recipes_table(p_recipes);
	}
	std::vector<int64_t> have(recipe_items.size(), 0);
	for (size_t i = 0; i < recipe_items.size(); i++) {
		const Variant v = p_counts.get(recipe_items[i], 0);
		have[i] = (int64_t)v;
	}
	int changed = 0;
	for (size_t ri = 0; ri < compiled_recipes.size(); ri++) {
		CompiledRecipe &cr = compiled_recipes[ri];
		int32_t val = 0;
		if (!cr.hand) {
			val = 0;
		} else if (cr.server_craftable >= 0 || cr.empty_ing) {
			val = cr.server_craftable;
		} else {
			int64_t n = p_no_limit;
			for (const auto &pr : cr.ings) {
				const int64_t c = have[(size_t)pr.first] / (int64_t)pr.second;
				if (c < n) {
					n = c;
				}
			}
			val = (n != p_no_limit) ? (int32_t)n : -1;
		}
		if (cr.last_craftable != val) {
			cr.last_craftable = val;
			Dictionary r = p_recipes[(int64_t)ri];
			r["craftable"] = (int64_t)val;
			changed++;
		}
	}
	return changed;
}

// --- EntityInfo: fast native hover dirty-key hashing ---

namespace {
struct Hash128 {
	uint64_t h1 = 0x243f6a8885a308d3ULL;
	uint64_t h2 = 0x13198a2e03707344ULL;

	void mix(uint64_t v) {
		h1 = splitmix64(h1 ^ v);
		h2 = splitmix64(h2 + v * 0x9e3779b97f4a7c15ULL);
	}

	void mix_bytes(const void *p_data, size_t p_bytes) {
		const uint8_t *b = (const uint8_t *)p_data;
		uint64_t a = 14695981039346656037ULL;
		for (size_t i = 0; i < p_bytes; i++) {
			a ^= (uint64_t)b[i];
			a *= 1099511628211ULL;
		}
		mix(a ^ (uint64_t)p_bytes);
	}

	void mix_double(double d) {
		if (d == 0.0) {
			d = 0.0;  // normalize -0.0
		}
		uint64_t bits = 0;
		std::memcpy(&bits, &d, sizeof(bits));
		mix(bits);
	}

	void mix_string(const String &s) {
		CharString cs = s.utf8();
		const int len = cs.length();
		mix((uint64_t)len);
		if (len > 0 && cs.get_data() != nullptr) {
			mix_bytes(cs.get_data(), (size_t)len);
		}
	}

	void mix_variant(const Variant &v, int depth = 0) {
		const Variant::Type t = v.get_type();
		mix((uint64_t)t);
		if (depth > 32) {
			return;
		}
		switch (t) {
			case Variant::NIL:
				break;
			case Variant::BOOL:
				mix((bool)v ? 1ULL : 0ULL);
				break;
			case Variant::INT:
				mix((uint64_t)(int64_t)v);
				break;
			case Variant::FLOAT:
				mix_double((double)v);
				break;
			case Variant::STRING:
				mix_string((String)v);
				break;
			case Variant::STRING_NAME:
				mix_string(String((StringName)v));
				break;
			case Variant::VECTOR2: {
				const Vector2 u = v;
				mix_double(u.x);
				mix_double(u.y);
				break;
			}
			case Variant::VECTOR2I: {
				const Vector2i u = v;
				mix((uint64_t)(int64_t)u.x);
				mix((uint64_t)(int64_t)u.y);
				break;
			}
			case Variant::VECTOR3: {
				const Vector3 u = v;
				mix_double(u.x);
				mix_double(u.y);
				mix_double(u.z);
				break;
			}
			case Variant::VECTOR3I: {
				const Vector3i u = v;
				mix((uint64_t)(int64_t)u.x);
				mix((uint64_t)(int64_t)u.y);
				mix((uint64_t)(int64_t)u.z);
				break;
			}
			case Variant::COLOR: {
				const Color c = v;
				mix_double(c.r);
				mix_double(c.g);
				mix_double(c.b);
				mix_double(c.a);
				break;
			}
			case Variant::ARRAY: {
				const Array arr = v;
				const int64_t n = arr.size();
				mix((uint64_t)n);
				for (int64_t i = 0; i < n; i++) {
					mix_variant(arr[i], depth + 1);
				}
				break;
			}
			case Variant::DICTIONARY: {
				const Dictionary d = v;
				mix_dict(d, false, depth + 1);
				break;
			}
			default:
				mix_string(v.stringify());
				break;
		}
	}

	void mix_dict(const Dictionary &d, bool skip_bar_keys, int depth) {
		const Array keys = d.keys();
		const int64_t n = keys.size();
		uint64_t sum1 = 0;
		uint64_t xor2 = 0;
		int64_t kept = 0;
		for (int64_t i = 0; i < n; i++) {
			const Variant &k = keys[i];
			if (skip_bar_keys && k.get_type() == Variant::STRING) {
				const String ks = k;
				if (ks == "pr" || ks == "ps" || ks == "bn" || ks == "at") {
					continue;
				}
			}
			Hash128 eh;
			eh.mix_variant(k, depth);
			eh.mix(0x5555555555555555ULL);
			eh.mix_variant(d[k], depth);
			sum1 += splitmix64(eh.h1);
			xor2 ^= splitmix64(eh.h2);
			kept++;
		}
		mix((uint64_t)kept);
		mix(sum1);
		mix(xor2);
	}

	String to_hex() const {
		static const char HEX[] = "0123456789abcdef";
		char buf[33];
		for (int i = 0; i < 16; i++) {
			buf[i] = HEX[(h1 >> ((15 - i) * 4)) & 0xF];
			buf[16 + i] = HEX[(h2 >> ((15 - i) * 4)) & 0xF];
		}
		buf[32] = '\0';
		return String::utf8(buf, 32);
	}
};
} // namespace

String MapLayersNative::hover_dirty_key(const Variant &p_rec_key, const Dictionary &p_extra, double p_health,
		int64_t p_working, const Array &p_icon, int64_t p_stats_size, const Dictionary &p_effects, int64_t p_power,
		int64_t p_fluids_hash, bool p_full_tooltip) const {
	Hash128 h;
	h.mix_variant(p_rec_key);
	h.mix_dict(p_extra, false, 0);
	h.mix_double(p_health);
	h.mix((uint64_t)p_working);
	h.mix_variant(p_icon);
	h.mix((uint64_t)p_stats_size);
	h.mix_dict(p_effects, true, 0);
	h.mix((uint64_t)p_power);
	h.mix((uint64_t)p_fluids_hash);
	h.mix(p_effects.has("pr") ? 1ULL : 0ULL);
	h.mix(p_effects.has("bn") ? 1ULL : 0ULL);
	h.mix(p_full_tooltip ? 1ULL : 0ULL);
	return h.to_hex();
}

void MapLayersNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("clear_overlays"), &MapLayersNative::clear_overlays);
	ClassDB::bind_method(D_METHOD("set_chunk_chart", "chunk", "charted", "pollution", "overlays"),
			&MapLayersNative::set_chunk_chart);
	ClassDB::bind_method(D_METHOD("has_chunk", "chunk"), &MapLayersNative::has_chunk);
	ClassDB::bind_method(D_METHOD("overlay_chunk_count"), &MapLayersNative::overlay_chunk_count);
	ClassDB::bind_method(D_METHOD("charted_chunk_count"), &MapLayersNative::charted_chunk_count);
	ClassDB::bind_method(D_METHOD("query_electric_rects", "centre", "half_view", "scale_px", "screen_size"),
			&MapLayersNative::query_electric_rects);
	ClassDB::bind_method(D_METHOD("query_turret_circles", "centre", "half_view", "scale_px", "screen_size"),
			&MapLayersNative::query_turret_circles);
	ClassDB::bind_method(D_METHOD("query_artillery_circles", "centre", "half_view", "scale_px", "screen_size"),
			&MapLayersNative::query_artillery_circles);
	ClassDB::bind_method(D_METHOD("query_wire_lines", "centre", "half_view", "scale_px", "screen_size"),
			&MapLayersNative::query_wire_lines);
	ClassDB::bind_method(D_METHOD("query_roboport_rects", "ports", "kind_idx", "centre", "half_view", "scale_px",
								 "screen_size", "margin"),
			&MapLayersNative::query_roboport_rects);
	ClassDB::bind_method(D_METHOD("query_marks", "centre", "half_view", "scale_px", "screen_size", "want_mask"),
			&MapLayersNative::query_marks);
	ClassDB::bind_method(D_METHOD("query_pollution_rects", "centre", "half_view", "scale_px", "screen_size",
								 "pollution_full"),
			&MapLayersNative::query_pollution_rects);
	ClassDB::bind_method(D_METHOD("near_coverage_sig", "char_at", "radius"), &MapLayersNative::near_coverage_sig);
	ClassDB::bind_method(D_METHOD("coverage_sig", "coverage", "known", "si"), &MapLayersNative::coverage_sig);
	ClassDB::bind_method(D_METHOD("set_coverage", "coverage", "known", "all", "roboports_l"),
			&MapLayersNative::set_coverage);
	ClassDB::bind_method(D_METHOD("compute_unseen_runs", "first", "last", "char_at", "check_char", "char_radius",
								 "merge_runs"),
			&MapLayersNative::compute_unseen_runs);
	ClassDB::bind_method(D_METHOD("build_territory_mesh", "chunks_xy", "edges", "band", "striped"),
			&MapLayersNative::build_territory_mesh);
	ClassDB::bind_method(D_METHOD("count_territory_chunks_in_view", "chunks_xy", "view"),
			&MapLayersNative::count_territory_chunks_in_view);
	ClassDB::bind_method(D_METHOD("count_territory_edges_in_view", "edges", "view"),
			&MapLayersNative::count_territory_edges_in_view);
	ClassDB::bind_method(D_METHOD("batch_trains", "cars", "centre", "half_view", "scale_px", "screen_size"),
			&MapLayersNative::batch_trains);
	ClassDB::bind_method(D_METHOD("blit_chart_to_page", "page_buf", "page_px", "src_data", "src_w", "src_h", "src_fmt",
								 "dst_chunk_x", "dst_chunk_y", "chunk_px"),
			&MapLayersNative::blit_chart_to_page);
	ClassDB::bind_method(D_METHOD("chart_rgb_to_rgba", "n", "pal", "px", "dst_px"),
			&MapLayersNative::chart_rgb_to_rgba);
	ClassDB::bind_method(D_METHOD("cache_reset"), &MapLayersNative::cache_reset);
	ClassDB::bind_method(D_METHOD("cache_set_charted", "c", "time"), &MapLayersNative::cache_set_charted);
	ClassDB::bind_method(D_METHOD("cache_set_uncharted", "c"), &MapLayersNative::cache_set_uncharted);
	ClassDB::bind_method(D_METHOD("cache_sync_state", "charted", "uncharted"), &MapLayersNative::cache_sync_state);
	ClassDB::bind_method(D_METHOD("stale_runs", "block", "since"), &MapLayersNative::stale_runs);
	ClassDB::bind_method(D_METHOD("trim_block", "block", "frontier"), &MapLayersNative::trim_block);
	ClassDB::bind_method(D_METHOD("slot_dicts_from_protocol", "slots", "min_size"),
			&MapLayersNative::slot_dicts_from_protocol);
	ClassDB::bind_method(D_METHOD("diff_inventory_slots", "old_slots", "old_highlights", "new_slots",
								 "track_highlights", "now_msec"),
			&MapLayersNative::diff_inventory_slots);
	ClassDB::bind_method(D_METHOD("set_recipes_table", "recipes"), &MapLayersNative::set_recipes_table);
	ClassDB::bind_method(D_METHOD("recount_craftable", "recipes", "counts", "no_limit"),
			&MapLayersNative::recount_craftable);
	ClassDB::bind_method(D_METHOD("compute_craftable_counts", "counts", "no_limit"),
			&MapLayersNative::compute_craftable_counts);
	ClassDB::bind_method(D_METHOD("hover_dirty_key", "rec_key", "extra", "health", "working", "icon", "stats_size",
								 "effects", "power", "fluids_hash", "full_tooltip"),
			&MapLayersNative::hover_dirty_key, DEFVAL(false));
}
