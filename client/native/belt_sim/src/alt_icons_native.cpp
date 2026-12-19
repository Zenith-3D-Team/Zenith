// SPDX-License-Identifier: GPL-3.0-or-later
#include "alt_icons_native.h"

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/error_macros.hpp>
#include <godot_cpp/variant/char_string.hpp>
#include <godot_cpp/variant/transform3d.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <utility>

using namespace godot;

static inline uint64_t fnv1a_bytes(uint64_t p_h, const void *p_data, size_t p_bytes) {
	const uint8_t *b = (const uint8_t *)p_data;
	for (size_t i = 0; i < p_bytes; i++) {
		p_h ^= (uint64_t)b[i];
		p_h *= 1099511628211ULL;
	}
	return p_h;
}

template <typename T>
static inline uint64_t hash_packed(uint64_t p_h, const T &p_arr) {
	const int64_t n = p_arr.size();
	p_h = fnv1a_bytes(p_h, &n, sizeof(n));
	if (n > 0) {
		p_h = fnv1a_bytes(p_h, p_arr.ptr(), (size_t)n * sizeof(*p_arr.ptr()));
	}
	return p_h;
}

static inline uint64_t hash_chunk_arrays(const PackedVector3Array &p_anchors, const PackedFloat32Array &p_refs,
		const PackedInt32Array &p_starts, const PackedInt32Array &p_counts, const PackedByteArray &p_skip,
		const PackedVector2Array &p_offs, const PackedFloat32Array &p_sides, const PackedFloat32Array &p_pics) {
	uint64_t h = 14695981039346656037ULL;
	h = hash_packed(h, p_anchors);
	h = hash_packed(h, p_refs);
	h = hash_packed(h, p_starts);
	h = hash_packed(h, p_counts);
	h = hash_packed(h, p_skip);
	h = hash_packed(h, p_offs);
	h = hash_packed(h, p_sides);
	h = hash_packed(h, p_pics);
	return h;
}

static inline void pack_transform3d(const Transform3D &p_t, float *p_out) {
	p_out[0] = (float)p_t.basis.rows[0][0];
	p_out[1] = (float)p_t.basis.rows[0][1];
	p_out[2] = (float)p_t.basis.rows[0][2];
	p_out[3] = (float)p_t.origin.x;
	p_out[4] = (float)p_t.basis.rows[1][0];
	p_out[5] = (float)p_t.basis.rows[1][1];
	p_out[6] = (float)p_t.basis.rows[1][2];
	p_out[7] = (float)p_t.origin.y;
	p_out[8] = (float)p_t.basis.rows[2][0];
	p_out[9] = (float)p_t.basis.rows[2][1];
	p_out[10] = (float)p_t.basis.rows[2][2];
	p_out[11] = (float)p_t.origin.z;
}

static inline std::string to_std_str(const Variant &p_v) {
	String s = p_v;
	CharString cs = s.utf8();
	return std::string(cs.get_data() ? cs.get_data() : "", (size_t)cs.length());
}

// alt_overlay.gd's _order_key: the depth along the view, in 64-bit floats from the 32-bit components, summed
// left to right as GDScript does (no contraction: MSVC's /fp:precise does not fuse).
static inline double order_key(double p_fx, double p_fy, double p_fz, double p_ax, double p_ay, double p_az) {
	double a = p_fx * p_ax;
	double b = p_fy * p_ay;
	double c = p_fz * p_az;
	double s = a + b;
	return s + c;
}

template <typename T>
static inline bool same_bytes(const T &p_a, const T &p_b) {
	const int64_t n = p_a.size();
	if (n != p_b.size()) {
		return false;
	}
	if (n == 0) {
		return true;
	}
	return std::memcmp(p_a.ptr(), p_b.ptr(), (size_t)n * sizeof(*p_a.ptr())) == 0;
}

bool AltIconsNative::set_chunk(Vector2i p_c, const PackedVector3Array &p_anchors, const PackedFloat32Array &p_refs,
		const PackedInt32Array &p_cell_start, const PackedInt32Array &p_cell_count, const PackedByteArray &p_skip,
		const PackedVector2Array &p_cell_offset, const PackedFloat32Array &p_cell_side,
		const PackedFloat32Array &p_cell_pic) {
	const int64_t ne = p_anchors.size();
	const int64_t nc = p_cell_offset.size();
	bool valid = p_refs.size() == ne && p_cell_start.size() == ne && p_cell_count.size() == ne && p_skip.size() == ne
			&& p_cell_side.size() == nc && p_cell_pic.size() == nc;
	if (valid) {
		const int32_t *st = p_cell_start.ptr();
		const int32_t *cn = p_cell_count.ptr();
		for (int64_t i = 0; i < ne && valid; i++) {
			valid = st[i] >= 0 && cn[i] >= 0 && (int64_t)st[i] + cn[i] <= nc;
		}
	}
	ERR_FAIL_COND_V_MSG(!valid, false, "AltIconsNative.set_chunk: arrays of mismatched sizes or cells out of range");
	const int64_t k = key_of(p_c.x, p_c.y);
	const uint64_t h = hash_chunk_arrays(p_anchors, p_refs, p_cell_start, p_cell_count, p_skip,
			p_cell_offset, p_cell_side, p_cell_pic);
	auto it = chunks.find(k);
	if (it != chunks.end()) {
		Chunk &ch = it->second;
		if (ch.desc_hash == h && same_bytes(ch.anchors, p_anchors) && same_bytes(ch.refs, p_refs)
				&& same_bytes(ch.cell_start, p_cell_start) && same_bytes(ch.cell_count, p_cell_count)
				&& same_bytes(ch.skip, p_skip) && same_bytes(ch.cell_offset, p_cell_offset)
				&& same_bytes(ch.cell_side, p_cell_side) && same_bytes(ch.cell_pic, p_cell_pic)) {
			return false;
		}
	}
	Chunk &ch = chunks[k];
	ch.x = p_c.x;
	ch.y = p_c.y;
	ch.desc_hash = h;
	ch.anchors = p_anchors;
	ch.refs = p_refs;
	ch.cell_start = p_cell_start;
	ch.cell_count = p_cell_count;
	ch.skip = p_skip;
	ch.cell_offset = p_cell_offset;
	ch.cell_side = p_cell_side;
	ch.cell_pic = p_cell_pic;
	ch.block_ok = false;
	return true;
}

int AltIconsNative::set_chunk_caches(Vector2i p_c, const Array &p_caches, bool p_erase_if_empty) {
	const int64_t n_sub = p_caches.size();
	int64_t total_ne = 0;
	int64_t total_nc = 0;
	for (int64_t si = 0; si < n_sub; si++) {
		const Variant &sv = p_caches[si];
		if (sv.get_type() != Variant::ARRAY) {
			continue;
		}
		Array sub = sv;
		if (sub.size() < 8) {
			continue;
		}
		PackedVector3Array anc = sub[0];
		PackedFloat32Array rf = sub[1];
		PackedInt32Array st = sub[2];
		PackedInt32Array cn = sub[3];
		PackedByteArray sk = sub[4];
		PackedVector2Array off = sub[5];
		PackedFloat32Array sd = sub[6];
		PackedFloat32Array pc = sub[7];
		const int64_t ne = anc.size();
		const int64_t nc = off.size();
		bool ok = rf.size() == ne && st.size() == ne && cn.size() == ne && sk.size() == ne
				&& sd.size() == nc && pc.size() == nc;
		if (ok) {
			const int32_t *stp = st.ptr();
			const int32_t *cnp = cn.ptr();
			for (int64_t i = 0; i < ne && ok; i++) {
				ok = stp[i] >= 0 && cnp[i] >= 0 && (int64_t)stp[i] + cnp[i] <= nc;
			}
		}
		ERR_FAIL_COND_V_MSG(!ok, 0, "AltIconsNative.set_chunk_caches: sub-cache arrays mismatched or out of range");
		total_ne += ne;
		total_nc += nc;
	}
	const int64_t k = key_of(p_c.x, p_c.y);
	if (total_ne == 0) {
		if (p_erase_if_empty) {
			return chunks.erase(k) > 0 ? -1 : 0;
		}
		auto it = chunks.find(k);
		if (it != chunks.end() && it->second.anchors.is_empty()) {
			return 0;
		}
		Chunk &ch = chunks[k];
		ch = Chunk();
		ch.x = p_c.x;
		ch.y = p_c.y;
		ch.desc_hash = hash_chunk_arrays(ch.anchors, ch.refs, ch.cell_start, ch.cell_count, ch.skip,
				ch.cell_offset, ch.cell_side, ch.cell_pic);
		return 1;
	}
	PackedVector3Array anchors;
	PackedFloat32Array refs;
	PackedInt32Array starts;
	PackedInt32Array counts;
	PackedByteArray skip;
	PackedVector2Array offs;
	PackedFloat32Array sides;
	PackedFloat32Array pics;
	anchors.resize(total_ne);
	refs.resize(total_ne);
	starts.resize(total_ne);
	counts.resize(total_ne);
	skip.resize(total_ne);
	offs.resize(total_nc);
	sides.resize(total_nc);
	pics.resize(total_nc);
	Vector3 *anc_w = anchors.ptrw();
	float *ref_w = refs.ptrw();
	int32_t *st_w = starts.ptrw();
	int32_t *cn_w = counts.ptrw();
	uint8_t *sk_w = skip.ptrw();
	Vector2 *off_w = offs.ptrw();
	float *sd_w = sides.ptrw();
	float *pc_w = pics.ptrw();
	int64_t e_at = 0;
	int64_t c_at = 0;
	for (int64_t si = 0; si < n_sub; si++) {
		const Variant &sv = p_caches[si];
		if (sv.get_type() != Variant::ARRAY) {
			continue;
		}
		Array sub = sv;
		if (sub.size() < 8) {
			continue;
		}
		PackedVector3Array anc = sub[0];
		const int64_t ne = anc.size();
		if (ne == 0) {
			continue;
		}
		PackedFloat32Array rf = sub[1];
		PackedInt32Array st = sub[2];
		PackedInt32Array cn = sub[3];
		PackedByteArray sk = sub[4];
		PackedVector2Array off = sub[5];
		PackedFloat32Array sd = sub[6];
		PackedFloat32Array pc = sub[7];
		const int64_t nc = off.size();
		std::memcpy(anc_w + e_at, anc.ptr(), (size_t)ne * sizeof(Vector3));
		std::memcpy(ref_w + e_at, rf.ptr(), (size_t)ne * sizeof(float));
		const int32_t *stp = st.ptr();
		const int32_t base = (int32_t)c_at;
		for (int64_t i = 0; i < ne; i++) {
			st_w[e_at + i] = stp[i] + base;
		}
		std::memcpy(cn_w + e_at, cn.ptr(), (size_t)ne * sizeof(int32_t));
		std::memcpy(sk_w + e_at, sk.ptr(), (size_t)ne * sizeof(uint8_t));
		if (nc > 0) {
			std::memcpy(off_w + c_at, off.ptr(), (size_t)nc * sizeof(Vector2));
			std::memcpy(sd_w + c_at, sd.ptr(), (size_t)nc * sizeof(float));
			std::memcpy(pc_w + c_at, pc.ptr(), (size_t)nc * sizeof(float));
		}
		e_at += ne;
		c_at += nc;
	}
	const uint64_t h = hash_chunk_arrays(anchors, refs, starts, counts, skip, offs, sides, pics);
	auto it = chunks.find(k);
	if (it != chunks.end()) {
		Chunk &ch = it->second;
		if (ch.desc_hash == h && same_bytes(ch.anchors, anchors) && same_bytes(ch.refs, refs)
				&& same_bytes(ch.cell_start, starts) && same_bytes(ch.cell_count, counts)
				&& same_bytes(ch.skip, skip) && same_bytes(ch.cell_offset, offs)
				&& same_bytes(ch.cell_side, sides) && same_bytes(ch.cell_pic, pics)) {
			return 0;
		}
	}
	Chunk &ch = chunks[k];
	ch.x = p_c.x;
	ch.y = p_c.y;
	ch.desc_hash = h;
	ch.anchors = anchors;
	ch.refs = refs;
	ch.cell_start = starts;
	ch.cell_count = counts;
	ch.skip = skip;
	ch.cell_offset = offs;
	ch.cell_side = sides;
	ch.cell_pic = pics;
	ch.block_ok = false;
	return 1;
}

int64_t AltIconsNative::hash_chunk_cache(const PackedVector3Array &p_anchors, const PackedFloat32Array &p_refs,
		const PackedInt32Array &p_cell_start, const PackedInt32Array &p_cell_count, const PackedByteArray &p_skip,
		const PackedVector2Array &p_cell_offset, const PackedFloat32Array &p_cell_side,
		const PackedFloat32Array &p_cell_pic) const {
	if (p_anchors.is_empty()) {
		return 0;
	}
	uint64_t h = hash_chunk_arrays(p_anchors, p_refs, p_cell_start, p_cell_count, p_skip,
			p_cell_offset, p_cell_side, p_cell_pic);
	return h == 0 ? 1 : (int64_t)h;
}

PackedFloat32Array AltIconsNative::pack_pics(const PackedInt32Array &p_tex_layers,
		const PackedInt32Array &p_mark_layers) const {
	const int64_t n = p_tex_layers.size();
	ERR_FAIL_COND_V_MSG(p_mark_layers.size() != n, PackedFloat32Array(),
			"AltIconsNative.pack_pics: tex_layers and mark_layers size mismatch");
	PackedFloat32Array out;
	out.resize(n);
	if (n == 0) {
		return out;
	}
	const int32_t *tl = p_tex_layers.ptr();
	const int32_t *ml = p_mark_layers.ptr();
	float *w = out.ptrw();
	for (int64_t i = 0; i < n; i++) {
		w[i] = (float)(tl[i] + 4096 * (ml[i] + 1));
	}
	return out;
}

PackedFloat32Array AltIconsNative::grid_layout(int p_n) const {
	PackedFloat32Array out;
	if (p_n <= 0) {
		return out;
	}
	const int cols = (int)std::ceil(std::sqrt((double)p_n));
	const int rows = (int)std::ceil((double)p_n / (double)cols);
	const float cell = 1.0f / (float)std::max(cols, rows);
	const float top = (1.0f - (float)rows * cell) * 0.5f;
	out.resize((int64_t)p_n * 3);
	float *w = out.ptrw();
	for (int i = 0; i < p_n; i++) {
		const int row = i / cols;
		const int in_row = std::min(cols, p_n - row * cols);
		const float left = (1.0f - (float)in_row * cell) * 0.5f;
		w[i * 3 + 0] = left + (float)(i % cols) * cell;
		w[i * 3 + 1] = top + (float)row * cell;
		w[i * 3 + 2] = cell;
	}
	return out;
}

PackedFloat32Array AltIconsNative::sequence_layout(int p_n, double p_sx, double p_sy, double p_scale, int p_per_row,
		int p_rows_max, double p_sep, double p_lift) const {
	PackedFloat32Array out;
	if (p_n <= 0) {
		return out;
	}
	const int per_row = std::max(1, p_per_row);
	const int rows_max = std::max(1, p_rows_max);
	const int n = std::min(p_n, per_row * rows_max);
	const double step = p_scale * p_sep;
	const int rows = (n + per_row - 1) / per_row;
	const double top = p_sy + p_lift * (double)(rows - 1);
	out.resize((int64_t)n * 3);
	float *w = out.ptrw();
	for (int i = 0; i < n; i++) {
		const int r = i / per_row;
		const int in_row = std::min(per_row, n - r * per_row);
		const int col = i % per_row;
		w[i * 3 + 0] = (float)(p_sx + ((double)col - (double)(in_row - 1) * 0.5) * step);
		w[i * 3 + 1] = (float)(top + (double)r * step);
		w[i * 3 + 2] = (float)p_scale;
	}
	return out;
}

bool AltIconsNative::erase_chunk(Vector2i p_c) {
	return chunks.erase(key_of(p_c.x, p_c.y)) > 0;
}

bool AltIconsNative::has_chunk(Vector2i p_c) const {
	return chunks.find(key_of(p_c.x, p_c.y)) != chunks.end();
}

void AltIconsNative::clear() {
	chunks.clear();
	last_count = 0;
}

int AltIconsNative::chunk_count() const {
	return (int)chunks.size();
}

int AltIconsNative::instance_count() const {
	return last_count;
}

// _gpu_fill: key = ((1 << 30) - clamp(floor(order_key * 256), +-2^30)) << 21 | n, sorted ascending.
void AltIconsNative::fill(Chunk &p_ch, const Vector3 &p_fwd) {
	if (p_ch.block_ok && p_ch.bfx == p_fwd.x && p_ch.bfy == p_fwd.y && p_ch.bfz == p_fwd.z) {
		return;
	}
	const double fx = (double)p_fwd.x, fy = (double)p_fwd.y, fz = (double)p_fwd.z;
	const int64_t ne = p_ch.anchors.size();
	const Vector3 *anc = p_ch.anchors.ptr();
	const int32_t *st = p_ch.cell_start.ptr();
	const int32_t *cn = p_ch.cell_count.ptr();
	const uint8_t *sk = p_ch.skip.ptr();
	sort_keys.clear();
	inst_ent.clear();
	inst_cell.clear();
	int64_t n = 0;
	const int64_t lim = (int64_t)1 << 30;
	for (int64_t ei = 0; ei < ne; ei++) {
		if (sk[ei] != 0) {
			continue;  // a beacon's modules: on the CPU while hovered
		}
		const Vector3 at = anc[ei];
		double f = std::floor(order_key(fx, fy, fz, (double)at.x, (double)at.y, (double)at.z) * 256.0);
		int64_t q = (int64_t)f;
		q = std::min(std::max(q, -lim), lim);
		const int64_t hi = (lim - q) << 21;
		for (int32_t ci = st[ei]; ci < st[ei] + cn[ei]; ci++) {
			sort_keys.push_back(hi | n);
			inst_ent.push_back((int32_t)ei);
			inst_cell.push_back(ci);
			n++;
		}
	}
	std::sort(sort_keys.begin(), sort_keys.end());
	p_ch.block.assign((size_t)n * FLOATS, 0.0f);
	const float *rf = p_ch.refs.ptr();
	const Vector2 *off = p_ch.cell_offset.ptr();
	const float *sd = p_ch.cell_side.ptr();
	const float *pc = p_ch.cell_pic.ptr();
	float *d = p_ch.block.data();
	const int64_t mask = ((int64_t)1 << 21) - 1;
	for (int64_t k = 0; k < n; k++) {
		const int64_t i = sort_keys[(size_t)k] & mask;
		const int32_t ei = inst_ent[(size_t)i];
		const int32_t ci = inst_cell[(size_t)i];
		const Vector3 at = anc[ei];
		float *o = d + k * FLOATS;
		o[0] = 1.0f;
		o[5] = 1.0f;
		o[8] = off[ci].x;
		o[9] = off[ci].y;
		o[10] = sd[ci];
		o[11] = pc[ci];
		o[12] = at.x;
		o[13] = at.y;
		o[14] = at.z;
		o[15] = rf[ei];
	}
	p_ch.block_ok = true;
	p_ch.bfx = p_fwd.x;
	p_ch.bfy = p_fwd.y;
	p_ch.bfz = p_fwd.z;
}

namespace {
struct Order {
	double key;
	int x;
	int y;
	void *ch;
};
} // namespace

// _gpu_sort_chunks: by -order_key(fwd, chunk centre) ascending, ties by x then y; then each chunk's block.
PackedFloat32Array AltIconsNative::build(Vector3 p_fwd) {
	const double fx = (double)p_fwd.x, fy = (double)p_fwd.y, fz = (double)p_fwd.z;
	std::vector<Order> list;
	list.reserve(chunks.size());
	int64_t total = 0;
	for (auto &kv : chunks) {
		Chunk &ch = kv.second;
		// Vector3(c.x * 32.0 + 16.0, 0.0, c.y * 32.0 + 16.0): 32-bit components.
		const float cx = (float)(ch.x * 32.0 + 16.0);
		const float cz = (float)(ch.y * 32.0 + 16.0);
		list.push_back({ -order_key(fx, fy, fz, (double)cx, 0.0, (double)cz), ch.x, ch.y, &ch });
		fill(ch, p_fwd);
		total += (int64_t)ch.block.size();
	}
	std::sort(list.begin(), list.end(), [](const Order &a, const Order &b) {
		if (a.key != b.key) {
			return a.key < b.key;
		}
		if (a.x != b.x) {
			return a.x < b.x;
		}
		return a.y < b.y;
	});
	PackedFloat32Array out;
	out.resize(total);
	float *w = out.ptrw();
	int64_t at = 0;
	for (const Order &e : list) {
		const Chunk &ch = *(const Chunk *)e.ch;
		const size_t sz = ch.block.size();
		if (sz > 0) {
			std::memcpy(w + at, ch.block.data(), sz * sizeof(float));
			at += (int64_t)sz;
		}
	}
	last_count = (int)(total / FLOATS);
	return out;
}

PackedFloat32Array AltIconsNative::chunk_data(Vector2i p_c, Vector3 p_fwd) {
	PackedFloat32Array out;
	auto it = chunks.find(key_of(p_c.x, p_c.y));
	if (it == chunks.end()) {
		return out;
	}
	fill(it->second, p_fwd);
	const std::vector<float> &b = it->second.block;
	out.resize((int64_t)b.size());
	if (!b.empty()) {
		std::memcpy(out.ptrw(), b.data(), b.size() * sizeof(float));
	}
	return out;
}

// Image.FORMAT_RF / RGF / RGBF: 1, 2 or 3 32-bit floats a texel (ground_height.gd keeps no other format).
static int64_t channels_of(int64_t p_format) {
	if (p_format == Image::FORMAT_RGBF) {
		return 3;
	}
	return p_format == Image::FORMAT_RGF ? 2 : 1;
}

void AltIconsNative::set_field(const Array &p_state) {
	field = Field();
	prev = Field();
	field_on = false;
	ERR_FAIL_COND_MSG(p_state.size() < 11, "AltIconsNative.set_field: a sample_state() of 11 entries expected");
	if (!(bool)p_state[0]) {
		return;
	}
	auto take = [](Field &f, const Variant &p_data, const Variant &p_format, const Variant &p_origin,
						const Variant &p_step, const Variant &p_size) {
		f.data = p_data;
		f.channels = channels_of((int64_t)p_format);
		const Vector2 o = p_origin;
		f.ox = (double)o.x;
		f.oz = (double)o.y;
		f.step = (double)p_step;
		const Vector2i sz = p_size;
		f.sx = sz.x;
		f.sz = sz.y;
		f.ok = f.sx > 0 && f.sz > 0 && f.data.size() >= f.sx * f.sz * f.channels * (int64_t)sizeof(float);
	};
	take(field, p_state[1], p_state[2], p_state[3], p_state[4], p_state[5]);
	take(prev, p_state[6], p_state[7], p_state[8], p_state[9], p_state[10]);
	field_on = field.ok;
}

// Godot's Math::lerp (GDScript's lerpf): from + (to - from) * weight, in doubles.
static inline double lerp_d(double p_from, double p_to, double p_weight) {
	return p_from + (p_to - p_from) * p_weight;
}

static inline int64_t clamp_i(int64_t p_v, int64_t p_lo, int64_t p_hi) {
	return p_v < p_lo ? p_lo : (p_v > p_hi ? p_hi : p_v);
}

// ground_height.gd's _at_in, channel 0: bilinear between texel centres at origin + (i + 0.5) * step, 0 outside.
double AltIconsNative::at_in(const Field &p_f, double p_x, double p_z) {
	const double gx = (p_x - p_f.ox) / p_f.step - 0.5;
	const double gz = (p_z - p_f.oz) / p_f.step - 0.5;
	if (gx < -0.5 || gz < -0.5 || gx > (double)p_f.sx - 0.5 || gz > (double)p_f.sz - 0.5) {
		return 0.0;
	}
	const int64_t ix = (int64_t)std::floor(gx);
	const int64_t iz = (int64_t)std::floor(gz);
	const double fx = gx - (double)ix;
	const double fz = gz - (double)iz;
	const int64_t x0 = clamp_i(ix, 0, p_f.sx - 1);
	const int64_t x1 = clamp_i(ix + 1, 0, p_f.sx - 1);
	const int64_t z0 = clamp_i(iz, 0, p_f.sz - 1);
	const int64_t z1 = clamp_i(iz + 1, 0, p_f.sz - 1);
	const float *d = (const float *)p_f.data.ptr();
	const int64_t ch = p_f.channels;
	const double a = lerp_d((double)d[(z0 * p_f.sx + x0) * ch], (double)d[(z0 * p_f.sx + x1) * ch], fx);
	const double b = lerp_d((double)d[(z1 * p_f.sx + x0) * ch], (double)d[(z1 * p_f.sx + x1) * ch], fx);
	return lerp_d(a, b, fz);
}

PackedVector3Array AltIconsNative::lift(const PackedVector3Array &p_anchors, const PackedFloat64Array &p_flat,
		double p_mix) const {
	PackedVector3Array out = p_anchors;
	const int64_t n = p_anchors.size();
	ERR_FAIL_COND_V_MSG(p_flat.size() != n, out, "AltIconsNative.lift: anchors and flat heights of different sizes");
	if (n == 0) {
		return out;
	}
	Vector3 *w = out.ptrw();
	const double *fl = p_flat.ptr();
	for (int64_t i = 0; i < n; i++) {
		const double x = (double)w[i].x;
		const double z = (double)w[i].z;
		double h = 0.0;
		if (field_on) {
			h = at_in(field, x, z);
			if (p_mix < 1.0) {
				const double p = prev.ok ? at_in(prev, x, z) : 0.0;
				h = lerp_d(p, h, p_mix);
			}
		}
		w[i].y = (real_t)(fl[i] + h);
	}
	return out;
}

PackedFloat32Array AltIconsNative::pack_mover_icons(Vector3 p_fwd, const PackedVector3Array &p_anchors,
		const PackedFloat32Array &p_refs, const PackedInt32Array &p_cell_start, const PackedInt32Array &p_cell_count,
		const PackedVector2Array &p_cell_offset, const PackedFloat32Array &p_cell_side,
		const PackedFloat32Array &p_cell_pic, bool p_apply_field, double p_mix) const {
	PackedFloat32Array out;
	const int64_t ne = p_anchors.size();
	const int64_t nc = p_cell_offset.size();
	if (ne == 0 || nc == 0) {
		return out;
	}
	bool valid = p_refs.size() == ne && p_cell_start.size() == ne && p_cell_count.size() == ne
			&& p_cell_side.size() == nc && p_cell_pic.size() == nc;
	const int32_t *st = p_cell_start.ptr();
	const int32_t *cn = p_cell_count.ptr();
	if (valid) {
		for (int64_t i = 0; i < ne && valid; i++) {
			valid = st[i] >= 0 && cn[i] >= 0 && (int64_t)st[i] + cn[i] <= nc;
		}
	}
	ERR_FAIL_COND_V_MSG(!valid, out, "AltIconsNative.pack_mover_icons: arrays mismatched or out of range");

	const Vector3 *anc = p_anchors.ptr();
	const float *rf = p_refs.ptr();
	const Vector2 *off = p_cell_offset.ptr();
	const float *sd = p_cell_side.ptr();
	const float *pc = p_cell_pic.ptr();

	std::vector<Vector3> lifted;
	if (p_apply_field && field_on) {
		lifted.resize((size_t)ne);
		for (int64_t i = 0; i < ne; i++) {
			Vector3 at = anc[i];
			double h = at_in(field, (double)at.x, (double)at.z);
			if (p_mix < 1.0) {
				const double p = prev.ok ? at_in(prev, (double)at.x, (double)at.z) : 0.0;
				h = lerp_d(p, h, p_mix);
			}
			at.y = (real_t)((double)at.y + h);
			lifted[(size_t)i] = at;
		}
		anc = lifted.data();
	}

	const double fx = (double)p_fwd.x, fy = (double)p_fwd.y, fz = (double)p_fwd.z;
	std::vector<int64_t> keys;
	std::vector<int32_t> ents;
	std::vector<int32_t> cells;
	keys.reserve((size_t)nc);
	ents.reserve((size_t)nc);
	cells.reserve((size_t)nc);
	int64_t n = 0;
	const int64_t lim = (int64_t)1 << 30;
	for (int64_t ei = 0; ei < ne; ei++) {
		const Vector3 at = anc[ei];
		const double f = std::floor(order_key(fx, fy, fz, (double)at.x, (double)at.y, (double)at.z) * 256.0);
		int64_t q = std::min(std::max((int64_t)f, -lim), lim);
		const int64_t hi = (lim - q) << 21;
		for (int32_t ci = st[ei]; ci < st[ei] + cn[ei]; ci++) {
			keys.push_back(hi | n);
			ents.push_back((int32_t)ei);
			cells.push_back(ci);
			n++;
		}
	}
	if (n == 0) {
		return out;
	}
	std::sort(keys.begin(), keys.end());
	out.resize(n * FLOATS);
	float *d = out.ptrw();
	std::memset(d, 0, (size_t)n * FLOATS * sizeof(float));
	const int64_t mask = ((int64_t)1 << 21) - 1;
	for (int64_t k = 0; k < n; k++) {
		const int64_t i = keys[(size_t)k] & mask;
		const int32_t ei = ents[(size_t)i];
		const int32_t ci = cells[(size_t)i];
		const Vector3 at = anc[ei];
		float *o = d + k * FLOATS;
		o[0] = 1.0f;
		o[5] = 1.0f;
		o[8] = off[ci].x;
		o[9] = off[ci].y;
		o[10] = sd[ci];
		o[11] = pc[ci];
		o[12] = at.x;
		o[13] = at.y;
		o[14] = at.z;
		o[15] = rf[ei];
	}
	return out;
}

void AltIconsNative::arrows_clear() {
	arrow_chunks.clear();
	for (int i = 0; i < 3; i++) {
		last_arrow_sig[i] = 0;
		last_arrow_valid[i] = false;
	}
	last_fluid_sig.clear();
}

bool AltIconsNative::arrows_erase_chunk(Vector2i p_c) {
	return arrow_chunks.erase(key_of(p_c.x, p_c.y)) > 0;
}

void AltIconsNative::arrows_set_chunk(Vector2i p_c, int64_t p_ver, const Array &p_kinds_xforms,
		const Dictionary &p_fluid_xforms) {
	const int64_t k = key_of(p_c.x, p_c.y);
	ArrowChunk &ac = arrow_chunks[k];
	ac.x = p_c.x;
	ac.y = p_c.y;
	ac.ver = p_ver;
	for (int kind = 0; kind < 3; kind++) {
		ac.kinds[kind].clear();
		if (kind < p_kinds_xforms.size() && p_kinds_xforms[kind].get_type() == Variant::ARRAY) {
			Array arr = p_kinds_xforms[kind];
			const int64_t n = arr.size();
			if (n > 0) {
				ac.kinds[kind].resize((size_t)n * 12);
				float *w = ac.kinds[kind].data();
				for (int64_t i = 0; i < n; i++) {
					const Transform3D t = arr[i];
					pack_transform3d(t, w + i * 12);
				}
			}
		}
	}
	ac.fluids.clear();
	Array fkeys = p_fluid_xforms.keys();
	for (int64_t fi = 0; fi < fkeys.size(); fi++) {
		const Variant &fk = fkeys[fi];
		const Variant &fv = p_fluid_xforms[fk];
		if (fv.get_type() != Variant::ARRAY) {
			continue;
		}
		Array arr = fv;
		const int64_t n = arr.size();
		if (n <= 0) {
			continue;
		}
		std::vector<float> &vec = ac.fluids[to_std_str(fk)];
		vec.resize((size_t)n * 12);
		float *w = vec.data();
		for (int64_t i = 0; i < n; i++) {
			const Transform3D t = arr[i];
			pack_transform3d(t, w + i * 12);
		}
	}
}

Array AltIconsNative::arrows_build_kind(int p_kind, const PackedInt32Array &p_chunks_xy, int p_alloc_cap) {
	Array res;
	if (p_kind < 0 || p_kind >= 3) {
		res.push_back(false);
		res.push_back(0);
		return res;
	}
	const int64_t n_coords = p_chunks_xy.size();
	const int32_t *xy = p_chunks_xy.ptr();
	uint64_t sig = 14695981039346656037ULL;
	int64_t total_inst = 0;
	std::vector<const std::vector<float> *> blocks;
	blocks.reserve((size_t)(n_coords / 2));
	for (int64_t i = 0; i + 1 < n_coords; i += 2) {
		const int cx = xy[i];
		const int cy = xy[i + 1];
		auto it = arrow_chunks.find(key_of(cx, cy));
		if (it == arrow_chunks.end()) {
			continue;
		}
		const ArrowChunk &ac = it->second;
		const std::vector<float> &v = ac.kinds[p_kind];
		if (v.empty()) {
			continue;
		}
		sig = fnv1a_bytes(sig, &cx, sizeof(cx));
		sig = fnv1a_bytes(sig, &cy, sizeof(cy));
		sig = fnv1a_bytes(sig, &ac.ver, sizeof(ac.ver));
		total_inst += (int64_t)(v.size() / 12);
		blocks.push_back(&v);
	}
	if (last_arrow_valid[p_kind] && last_arrow_sig[p_kind] == sig) {
		res.push_back(false);
		res.push_back((int)total_inst);
		return res;
	}
	last_arrow_valid[p_kind] = true;
	last_arrow_sig[p_kind] = sig;
	res.push_back(true);
	res.push_back((int)total_inst);
	PackedFloat32Array buf;
	int cap = p_alloc_cap;
	if (total_inst > 0) {
		if (cap < (int)total_inst) {
			cap = std::max((int)total_inst, cap * 2);
		}
		buf.resize((int64_t)cap * 12);
		float *w = buf.ptrw();
		int64_t at = 0;
		for (const std::vector<float> *vp : blocks) {
			std::memcpy(w + at, vp->data(), vp->size() * sizeof(float));
			at += (int64_t)vp->size();
		}
		if (at < (int64_t)cap * 12) {
			std::memset(w + at, 0, ((int64_t)cap * 12 - at) * sizeof(float));
		}
	}
	res.push_back(buf);
	res.push_back(cap);
	return res;
}

Dictionary AltIconsNative::arrows_build_fluids(const PackedInt32Array &p_chunks_xy, const Dictionary &p_fluid_caps) {
	struct FluidAcc {
		uint64_t sig = 14695981039346656037ULL;
		int64_t total_inst = 0;
		std::vector<const std::vector<float> *> blocks;
	};
	std::unordered_map<std::string, FluidAcc> acc;
	const int64_t n_coords = p_chunks_xy.size();
	const int32_t *xy = p_chunks_xy.ptr();
	for (int64_t i = 0; i + 1 < n_coords; i += 2) {
		const int cx = xy[i];
		const int cy = xy[i + 1];
		auto it = arrow_chunks.find(key_of(cx, cy));
		if (it == arrow_chunks.end()) {
			continue;
		}
		const ArrowChunk &ac = it->second;
		for (const auto &kv : ac.fluids) {
			if (kv.second.empty()) {
				continue;
			}
			FluidAcc &fa = acc[kv.first];
			fa.sig = fnv1a_bytes(fa.sig, &cx, sizeof(cx));
			fa.sig = fnv1a_bytes(fa.sig, &cy, sizeof(cy));
			fa.sig = fnv1a_bytes(fa.sig, &ac.ver, sizeof(ac.ver));
			fa.total_inst += (int64_t)(kv.second.size() / 12);
			fa.blocks.push_back(&kv.second);
		}
	}
	Array cap_keys = p_fluid_caps.keys();
	for (int64_t i = 0; i < cap_keys.size(); i++) {
		std::string fs = to_std_str(cap_keys[i]);
		if (acc.find(fs) == acc.end()) {
			acc[fs];  // empty: needs clearing if previously non-empty
		}
	}
	Dictionary out;
	for (const auto &kv : acc) {
		const std::string &fs = kv.first;
		const FluidAcc &fa = kv.second;
		String gfs = String::utf8(fs.c_str(), (int)fs.size());
		auto sit = last_fluid_sig.find(fs);
		const bool same = (sit != last_fluid_sig.end() && sit->second == fa.sig);
		Array entry;
		if (same) {
			entry.push_back(false);
			entry.push_back((int)fa.total_inst);
			out[gfs] = entry;
			continue;
		}
		last_fluid_sig[fs] = fa.sig;
		int cap = p_fluid_caps.has(gfs) ? (int)p_fluid_caps[gfs] : 0;
		entry.push_back(true);
		entry.push_back((int)fa.total_inst);
		PackedFloat32Array buf;
		if (fa.total_inst > 0) {
			if (cap < (int)fa.total_inst) {
				cap = std::max((int)fa.total_inst, cap * 2);
			}
			buf.resize((int64_t)cap * 12);
			float *w = buf.ptrw();
			int64_t at = 0;
			for (const std::vector<float> *vp : fa.blocks) {
				std::memcpy(w + at, vp->data(), vp->size() * sizeof(float));
				at += (int64_t)vp->size();
			}
			if (at < (int64_t)cap * 12) {
				std::memset(w + at, 0, ((int64_t)cap * 12 - at) * sizeof(float));
			}
		}
		entry.push_back(buf);
		entry.push_back(cap);
		out[gfs] = entry;
	}
	return out;
}

PackedFloat32Array AltIconsNative::pack_xforms_3d(const Array &p_xforms, int p_alloc_cap) const {
	const int64_t n = p_xforms.size();
	const int64_t cap = std::max<int64_t>(n, p_alloc_cap);
	PackedFloat32Array buf;
	if (cap <= 0) {
		return buf;
	}
	buf.resize(cap * 12);
	float *w = buf.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const Transform3D t = p_xforms[i];
		pack_transform3d(t, w + i * 12);
	}
	if (cap > n) {
		std::memset(w + n * 12, 0, (size_t)(cap - n) * 12 * sizeof(float));
	}
	return buf;
}

PackedFloat32Array AltIconsNative::pack_points_mm(const PackedVector3Array &p_points, double p_scale,
		int p_alloc_cap) const {
	const int64_t n = p_points.size();
	const int64_t cap = std::max<int64_t>(n, p_alloc_cap);
	PackedFloat32Array buf;
	if (cap <= 0) {
		return buf;
	}
	buf.resize(cap * 12);
	float *w = buf.ptrw();
	std::memset(w, 0, (size_t)cap * 12 * sizeof(float));
	const float s = (float)p_scale;
	const Vector3 *pts = p_points.ptr();
	for (int64_t i = 0; i < n; i++) {
		float *o = w + i * 12;
		o[0] = s;
		o[3] = (float)pts[i].x;
		o[5] = s;
		o[7] = (float)pts[i].y;
		o[10] = s;
		o[11] = (float)pts[i].z;
	}
	return buf;
}

PackedFloat32Array AltIconsNative::pack_points_arr_mm(const Array &p_points, double p_scale, int p_alloc_cap) const {
	const int64_t n = p_points.size();
	const int64_t cap = std::max<int64_t>(n, p_alloc_cap);
	PackedFloat32Array buf;
	if (cap <= 0) {
		return buf;
	}
	buf.resize(cap * 12);
	float *w = buf.ptrw();
	std::memset(w, 0, (size_t)cap * 12 * sizeof(float));
	const float s = (float)p_scale;
	for (int64_t i = 0; i < n; i++) {
		const Vector3 p = p_points[i];
		float *o = w + i * 12;
		o[0] = s;
		o[3] = (float)p.x;
		o[5] = s;
		o[7] = (float)p.y;
		o[10] = s;
		o[11] = (float)p.z;
	}
	return buf;
}

PackedFloat32Array AltIconsNative::join_points_mm(const Array &p_chunks_points, double p_scale, int p_alloc_cap) const {
	int64_t total = 0;
	const int64_t nc = p_chunks_points.size();
	for (int64_t c = 0; c < nc; c++) {
		const PackedVector3Array pts = p_chunks_points[c];
		total += pts.size();
	}
	const int64_t cap = std::max<int64_t>(total, p_alloc_cap);
	PackedFloat32Array buf;
	if (cap <= 0) {
		return buf;
	}
	buf.resize(cap * 12);
	float *w = buf.ptrw();
	std::memset(w, 0, (size_t)cap * 12 * sizeof(float));
	const float s = (float)p_scale;
	int64_t at = 0;
	for (int64_t c = 0; c < nc; c++) {
		const PackedVector3Array pts = p_chunks_points[c];
		const int64_t n = pts.size();
		const Vector3 *p = pts.ptr();
		for (int64_t i = 0; i < n; i++) {
			float *o = w + (at + i) * 12;
			o[0] = s;
			o[3] = (float)p[i].x;
			o[5] = s;
			o[7] = (float)p[i].y;
			o[10] = s;
			o[11] = (float)p[i].z;
		}
		at += n;
	}
	return buf;
}

void AltIconsNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_chunk", "c", "anchors", "refs", "cell_start", "cell_count", "skip",
								 "cell_offset", "cell_side", "cell_pic"),
			&AltIconsNative::set_chunk);
	ClassDB::bind_method(D_METHOD("set_chunk_caches", "c", "caches", "erase_if_empty"),
			&AltIconsNative::set_chunk_caches, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("hash_chunk_cache", "anchors", "refs", "cell_start", "cell_count", "skip",
								 "cell_offset", "cell_side", "cell_pic"),
			&AltIconsNative::hash_chunk_cache);
	ClassDB::bind_method(D_METHOD("pack_pics", "tex_layers", "mark_layers"), &AltIconsNative::pack_pics);
	ClassDB::bind_method(D_METHOD("grid_layout", "n"), &AltIconsNative::grid_layout);
	ClassDB::bind_method(D_METHOD("sequence_layout", "n", "sx", "sy", "scale", "per_row", "rows_max", "sep", "lift"),
			&AltIconsNative::sequence_layout);
	ClassDB::bind_method(D_METHOD("erase_chunk", "c"), &AltIconsNative::erase_chunk);
	ClassDB::bind_method(D_METHOD("has_chunk", "c"), &AltIconsNative::has_chunk);
	ClassDB::bind_method(D_METHOD("clear"), &AltIconsNative::clear);
	ClassDB::bind_method(D_METHOD("chunk_count"), &AltIconsNative::chunk_count);
	ClassDB::bind_method(D_METHOD("instance_count"), &AltIconsNative::instance_count);
	ClassDB::bind_method(D_METHOD("build", "fwd"), &AltIconsNative::build);
	ClassDB::bind_method(D_METHOD("chunk_data", "c", "fwd"), &AltIconsNative::chunk_data);
	ClassDB::bind_method(D_METHOD("pack_mover_icons", "fwd", "anchors", "refs", "cell_start", "cell_count",
								 "cell_offset", "cell_side", "cell_pic", "apply_field", "mix"),
			&AltIconsNative::pack_mover_icons, DEFVAL(false), DEFVAL(1.0));
	ClassDB::bind_method(D_METHOD("set_field", "state"), &AltIconsNative::set_field);
	ClassDB::bind_method(D_METHOD("lift", "anchors", "flat", "mix"), &AltIconsNative::lift);
	ClassDB::bind_method(D_METHOD("arrows_clear"), &AltIconsNative::arrows_clear);
	ClassDB::bind_method(D_METHOD("arrows_erase_chunk", "c"), &AltIconsNative::arrows_erase_chunk);
	ClassDB::bind_method(D_METHOD("arrows_set_chunk", "c", "ver", "kinds_xforms", "fluid_xforms"),
			&AltIconsNative::arrows_set_chunk);
	ClassDB::bind_method(D_METHOD("arrows_build_kind", "kind", "chunks_xy", "alloc_cap"),
			&AltIconsNative::arrows_build_kind);
	ClassDB::bind_method(D_METHOD("arrows_build_fluids", "chunks_xy", "fluid_caps"),
			&AltIconsNative::arrows_build_fluids);
	ClassDB::bind_method(D_METHOD("pack_xforms_3d", "xforms", "alloc_cap"), &AltIconsNative::pack_xforms_3d);
	ClassDB::bind_method(D_METHOD("pack_points_mm", "points", "scale", "alloc_cap"), &AltIconsNative::pack_points_mm);
	ClassDB::bind_method(D_METHOD("pack_points_arr_mm", "points", "scale", "alloc_cap"),
			&AltIconsNative::pack_points_arr_mm);
	ClassDB::bind_method(D_METHOD("join_points_mm", "chunks_points", "scale", "alloc_cap"),
			&AltIconsNative::join_points_mm);
}
