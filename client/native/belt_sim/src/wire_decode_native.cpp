// SPDX-License-Identifier: GPL-3.0-or-later
// WireDecodeNative: binary frames, single-pass JSON+inf/nan parser, and decode helpers.
#include "wire_decode_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/array.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

using namespace godot;

namespace {

const uint8_t WIRE_MAGIC = 0xF3;
const int KIND_JSON = 0, KIND_DG = 1, KIND_MV = 16, KIND_BS = 17, KIND_BFAR = 18, KIND_CHUNK = 19, KIND_ENTS = 20,
		KIND_ST = 21, KIND_IH = 22, KIND_RB = 23, KIND_PB = 24, KIND_MST = 25;
const int RB_STRIDE = 11, ENT_STRIDE = 5, IH_STRIDE = 4, SX_STRIDE = 7, MV_STRIDE = 5, LANE_KEYS = 8;
const int FLAG_RELIABLE = 1;
const int BS_FIELD_COUNT = 8;
// lm, sl, ew, sh, pc, pu, dl, of; their stride as JSON has them (sl: by its count).
const char *BS_FIELDS[BS_FIELD_COUNT] = { "lm", "sl", "ew", "sh", "pc", "pu", "dl", "of" };
const int BS_STRIDES[BS_FIELD_COUNT] = { 12, 0, 4, 2, 5, 3, 1, 2 };

struct Buf {
	const uint8_t *d;
	int64_t size;
	uint32_t u32(int64_t at) const {
		uint32_t v;
		memcpy(&v, d + at, 4);
		return v;
	}
	int32_t s32(int64_t at) const {
		int32_t v;
		memcpy(&v, d + at, 4);
		return v;
	}
};

// A block: width u8 (4 or 8), count u32, then count signed numbers. ok false when it doesn't fit.
struct Block {
	bool ok = false;
	int width = 4;
	int64_t count = 0;
	int64_t data = 0; // offset of the first number
	int64_t next = 0;
};

Block block_at(const Buf &b, int64_t at, int64_t end) {
	Block r;
	if (at + 5 > end) {
		return r;
	}
	int width = b.d[at];
	int64_t count = b.u32(at + 1);
	if (width != 4 && width != 8) {
		return r;
	}
	int64_t a = at + 5;
	int64_t e = a + width * count;
	if (e > end) {
		return r;
	}
	r.ok = true;
	r.width = width;
	r.count = count;
	r.data = a;
	r.next = e;
	return r;
}

// The block's numbers as they are in the datagram (int32 or int64), as a Variant packed array.
Variant block_array(const Buf &b, const Block &k) {
	if (k.width == 4) {
		PackedInt32Array out;
		out.resize(k.count);
		if (k.count > 0) {
			memcpy(out.ptrw(), b.d + k.data, k.count * 4);
		}
		return out;
	}
	PackedInt64Array out;
	out.resize(k.count);
	if (k.count > 0) {
		memcpy(out.ptrw(), b.d + k.data, k.count * 8);
	}
	return out;
}

// The block's numbers widened to int64.
void block_wide(const Buf &b, const Block &k, std::vector<int64_t> &out) {
	out.resize(k.count);
	if (k.width == 8) {
		if (k.count > 0) {
			memcpy(out.data(), b.d + k.data, k.count * 8);
		}
	} else {
		for (int64_t i = 0; i < k.count; i++) {
			int32_t v;
			memcpy(&v, b.d + k.data + i * 4, 4);
			out[i] = v;
		}
	}
}

int64_t lane_key(int64_t unit, int64_t line) {
	if (line == 0) {
		return 0;
	}
	int64_t key = unit * LANE_KEYS + (line < 0 ? -line : line);
	return line > 0 ? key : -key;
}

PackedInt64Array to_packed64(const std::vector<int64_t> &v) {
	PackedInt64Array out;
	out.resize(v.size());
	if (!v.empty()) {
		memcpy(out.ptrw(), v.data(), v.size() * 8);
	}
	return out;
}

// One bs list from its block's layout (keys as two numbers) to JSON's. False when it doesn't add up.
bool bs_join(int field, const std::vector<int64_t> &flat, std::vector<int64_t> &out) {
	int64_t size = flat.size();
	const char *name = BS_FIELDS[field];
	if (strcmp(name, "of") == 0) {
		if (size % 2 != 0) {
			return false;
		}
		out = flat;
		return true;
	}
	if (strcmp(name, "sl") == 0) {
		int64_t i = 0;
		while (i < size) {
			if (i + 4 > size) {
				return false;
			}
			int64_t n = flat[i + 3];
			if (n < 0 || n > (size - i - 4) / 4) {
				return false;
			}
			out.push_back(lane_key(flat[i], flat[i + 1]));
			for (int64_t j = i + 2; j < i + 4 + n * 4; j++) {
				out.push_back(flat[j]);
			}
			i += 4 + n * 4;
		}
		return true;
	}
	bool lm = strcmp(name, "lm") == 0;
	int stride = BS_STRIDES[field];
	int64_t wide = stride + (lm ? 2 : 1);
	if (size % wide != 0) {
		return false;
	}
	for (int64_t i = 0; i < size; i += wide) {
		out.push_back(lane_key(flat[i], flat[i + 1]));
		if (lm) {
			for (int j = 2; j < 12; j++) {
				out.push_back(flat[i + j]);
			}
			out.push_back(lane_key(flat[i + 12], flat[i + 13]));
		} else if (stride > 1) {
			for (int j = 2; j < 1 + stride; j++) {
				out.push_back(flat[i + j]);
			}
		}
	}
	return true;
}

// MessageDecode.utf8_cleaned + get_string_from_utf8.
String text_of(const uint8_t *p, int64_t n) {
	// NUL ends a GDScript string read; the same here.
	int64_t len = 0;
	bool ascii = true;
	while (len < n && p[len] != 0) {
		if (p[len] >= 0x80) {
			ascii = false;
		}
		len++;
	}
	if (ascii && len == n) {
		return String::utf8((const char *)p, (int)n);
	}
	std::vector<uint8_t> out(p, p + n);
	int64_t i = 0;
	while (i < n) {
		int b = p[i];
		if (b < 0x80) {
			i++;
			continue;
		}
		int need = 0, lo = 0x80, hi = 0xBF;
		if (b >= 0xC2 && b <= 0xDF) {
			need = 1;
		} else if (b == 0xE0) {
			need = 2;
			lo = 0xA0;
		} else if (b >= 0xE1 && b <= 0xEF) {
			need = 2;
			if (b == 0xED) {
				hi = 0x9F;
			}
		} else if (b == 0xF0) {
			need = 3;
			lo = 0x90;
		} else if (b >= 0xF1 && b <= 0xF3) {
			need = 3;
		} else if (b == 0xF4) {
			need = 3;
			hi = 0x8F;
		}
		bool ok = need > 0 && i + need < n;
		if (ok) {
			for (int k = 0; k < need; k++) {
				int c = p[i + 1 + k];
				if (c < (k == 0 ? lo : 0x80) || c > (k == 0 ? hi : 0xBF)) {
					ok = false;
					break;
				}
			}
		}
		if (ok) {
			i += need + 1;
			continue;
		}
		out[i] = 0x3F;
		i++;
	}
	int64_t l2 = 0;
	while (l2 < n && out[l2] != 0) {
		l2++;
	}
	return String::utf8((const char *)out.data(), (int)l2);
}

// Each reader returns an empty Dictionary when the body doesn't add up.

Dictionary read_mv(const Buf &b, int flags, int64_t start, int64_t end) {
	Dictionary msg, none;
	int64_t p = start;
	if (p + 4 > end) {
		return none;
	}
	msg["t"] = "mv";
	msg["k"] = (int64_t)b.u32(p);
	p += 4;
	if (flags & FLAG_RELIABLE) {
		if (p + 4 > end) {
			return none;
		}
		msg["r"] = (int64_t)b.u32(p);
		p += 4;
	}
	if (p + 12 > end) {
		return none;
	}
	msg["part"] = (int64_t)b.u32(p);
	msg["parts"] = (int64_t)b.u32(p + 4);
	uint32_t period = b.u32(p + 8);
	if (period > 0) {
		msg["p"] = (int64_t)period;
	}
	Block k = block_at(b, p + 12, end);
	if (!k.ok || k.next != end || k.count % MV_STRIDE != 0) {
		return none;
	}
	msg["l"] = block_array(b, k);
	return msg;
}

Dictionary read_bs(const Buf &b, int flags, int64_t start, int64_t end, int version) {
	Dictionary msg, none;
	int64_t p = start;
	if (p + 4 > end) {
		return none;
	}
	msg["t"] = "bs";
	msg["k"] = (int64_t)b.u32(p);
	p += 4;
	if (flags & FLAG_RELIABLE) {
		if (p + 4 > end) {
			return none;
		}
		msg["r"] = (int64_t)b.u32(p);
		p += 4;
	}
	if (p + 32 > end) {
		return none;
	}
	msg["part"] = (int64_t)b.u32(p);
	msg["parts"] = (int64_t)b.u32(p + 4);
	msg["p"] = (int64_t)b.u32(p + 8);
	msg["w"] = (int64_t)b.u32(p + 12);
	msg["fx"] = (int64_t)b.s32(p + 16);
	msg["fy"] = (int64_t)b.s32(p + 20);
	msg["fr"] = (int64_t)b.u32(p + 24);
	if (b.u32(p + 28) != 0) {
		msg["ld"] = (int64_t)b.u32(p + 28);
	}
	p += 32;
	std::vector<int64_t> flat, joined;
	for (int f = 0; f < BS_FIELD_COUNT; f++) {
		Block k = block_at(b, p, end);
		if (!k.ok) {
			return none;
		}
		p = k.next;
		if (k.count == 0) {
			continue;
		}
		block_wide(b, k, flat);
		joined.clear();
		if (!bs_join(f, flat, joined)) {
			return none;
		}
		msg[BS_FIELDS[f]] = to_packed64(joined);
	}
	Block uids = block_at(b, p, end);
	if (!uids.ok || uids.next + 4 > end) {
		return none;
	}
	p = uids.next;
	int64_t n = b.u32(p);
	p += 4;
	int64_t text_end = p + n;
	if (text_end > end || (text_end != end && version < 5)) {
		return none;
	}
	if (text_end != end) {
		Block sx = block_at(b, text_end, end);
		// (Wire version 6: a part with lane groups has sx's block (maybe empty), then lg's, [gid, flags, n, key x n].)
		if (!sx.ok || (sx.next != end && version < 6) || sx.count % SX_STRIDE != 0) {
			return none;
		}
		if (sx.count > 0) {
			block_wide(b, sx, flat);
			msg["sx"] = to_packed64(flat);
		}
		if (sx.next != end) {
			Block lg = block_at(b, sx.next, end);
			// (Wire version 7: a part with the sources' schedule has lg's block (maybe empty), then ss's, sv's and sb's.)
			if (!lg.ok || (lg.next != end && version < 7)) {
				return none;
			}
			if (lg.count > 0) {
				block_wide(b, lg, flat);
				int64_t at = 0, size = (int64_t)flat.size();
				while (at < size) {
					if (at + 3 > size || flat[at + 2] < 1 || flat[at + 2] > size - at - 3) {
						return none;
					}
					at += 3 + flat[at + 2];
				}
				msg["lg"] = to_packed64(flat);
			}
			if (lg.next != end) {
				static const char *SCHED_FIELDS[3] = { "ss", "sv", "sb" };
				static const int64_t SCHED_STRIDE[3] = { 11, 12, 2 };
				int64_t at = lg.next;
				for (int f = 0; f < 3; f++) {
					Block k = block_at(b, at, end);
					if (!k.ok || k.count % SCHED_STRIDE[f] != 0) {
						return none;
					}
					at = k.next;
					if (k.count > 0) {
						block_wide(b, k, flat);
						msg[SCHED_FIELDS[f]] = to_packed64(flat);
					}
				}
				// (Wire version 8: a part with lane groups' summaries has gs's block after sb's, 6 numbers a record.)
				if (at != end && version >= 8) {
					Block k = block_at(b, at, end);
					if (!k.ok || k.count % 6 != 0) {
						return none;
					}
					at = k.next;
					if (k.count > 0) {
						block_wide(b, k, flat);
						msg["gs"] = to_packed64(flat);
					}
				}
				// (Wire version 8: a part with whole group reads has gs's block (maybe empty), then gr's: [gid, tick,
				// lanes, seq, key, n, (uid, item, pos, stack) x n] a lane.)
				if (at != end && version >= 8) {
					Block k = block_at(b, at, end);
					if (!k.ok) {
						return none;
					}
					at = k.next;
					if (k.count > 0) {
						block_wide(b, k, flat);
						size_t i = 0;
						while (i < flat.size()) {
							if (i + 6 > flat.size()) {
								return none;
							}
							int64_t lanes = flat[i + 2];
							int64_t seq = flat[i + 3];
							int64_t n = flat[i + 5];
							if (lanes < 1 || seq < 0 || seq >= lanes || n < 0 || n > (int64_t)(flat.size() - i - 6) / 4) {
								return none;
							}
							i += 6 + (size_t)n * 4;
						}
						msg["gr"] = to_packed64(flat);
					}
				}
				// (Wire version 9: trailing sp block of [uid, spoil_tick] pairs when present)
				if (at != end && version >= 9) {
					Block k = block_at(b, at, end);
					if (!k.ok || k.count % 2 != 0) {
						return none;
					}
					at = k.next;
					if (k.count > 0) {
						block_wide(b, k, flat);
						msg["sp"] = to_packed64(flat);
					}
				}
				// (Wire version 10: trailing pf block of [unit, line, tick, total, mid_pos, hash] joined to stride 5)
				if (at != end && version >= 10) {
					Block k = block_at(b, at, end);
					if (!k.ok || k.count % 6 != 0) {
						return none;
					}
					at = k.next;
					if (k.count > 0) {
						block_wide(b, k, flat);
						joined.clear();
						joined.reserve((flat.size() / 6) * 5);
						for (size_t i = 0; i < flat.size(); i += 6) {
							joined.push_back(lane_key(flat[i], flat[i + 1]));
							joined.push_back(flat[i + 2]);
							joined.push_back(flat[i + 3]);
							joined.push_back(flat[i + 4]);
							joined.push_back(flat[i + 5]);
						}
						msg["pf"] = to_packed64(joined);
					}
				}
				// (Wire version 10: trailing gh block of [gid, tick, state_stack, kind, total_n, front_uid, front_pos, back_pos], stride 8)
				if (at != end && version >= 10) {
					Block k = block_at(b, at, end);
					if (!k.ok || k.count % 8 != 0) {
						return none;
					}
					at = k.next;
					if (k.count > 0) {
						block_wide(b, k, flat);
						msg["gh"] = to_packed64(flat);
					}
				}
				if (at != end) {
					return none;
				}
			}
		}
	}
	if (n > 0 || uids.count > 0) {
		// get_string_from_utf8().split(","): count = commas + 1.
		std::vector<int64_t> ids;
		block_wide(b, uids, ids);
		String all = String::utf8((const char *)b.d + p, (int)n);
		PackedStringArray names = all.split(",");
		if (names.size() != (int64_t)ids.size()) {
			return none;
		}
		Array qu;
		for (int64_t j = 0; j < (int64_t)ids.size(); j++) {
			qu.append(ids[j]);
			qu.append(names[j]);
		}
		msg["qu"] = qu;
	}
	return msg;
}

Dictionary read_bfar(const Buf &b, int64_t start, int64_t end) {
	Dictionary msg, none;
	if (start + 12 > end) {
		return none;
	}
	msg["t"] = "bfar";
	msg["k"] = (int64_t)b.u32(start);
	msg["cx"] = (int64_t)b.s32(start + 4);
	msg["cy"] = (int64_t)b.s32(start + 8);
	int64_t p = start + 12;
	Block bl[3];
	for (int j = 0; j < 3; j++) {
		bl[j] = block_at(b, p, end);
		if (!bl[j].ok) {
			return none;
		}
		p = bl[j].next;
	}
	int64_t lc = bl[0].count, cc = bl[1].count, hc = bl[2].count;
	if (p != end || lc % 5 != 0 || cc * 5 != lc * 2 || (hc != 0 && hc != cc)) {
		return none;
	}
	msg["l"] = block_array(b, bl[0]);
	msg["c"] = block_array(b, bl[1]);
	if (hc != 0) {
		msg["h"] = block_array(b, bl[2]);
	}
	return msg;
}

int64_t num_at(const Buf &b, const Block &k, int64_t i) {
	if (k.width == 8) {
		int64_t v;
		memcpy(&v, b.d + k.data + i * 8, 8);
		return v;
	}
	return b.s32(k.data + i * 4);
}

Dictionary read_v3(const Buf &b, int kind, int flags, int64_t start, int64_t end) {
	Dictionary msg, none;
	int64_t p = start;
	if (p + 4 > end) {
		return none;
	}
	msg["k"] = (int64_t)b.u32(p);
	p += 4;
	if (flags & FLAG_RELIABLE) {
		if (p + 4 > end) {
			return none;
		}
		msg["r"] = (int64_t)b.u32(p);
		p += 4;
	}
	if (kind == KIND_CHUNK) {
		if (p + 24 > end) {
			return none;
		}
		msg["t"] = "chunk";
		msg["cx"] = (int64_t)b.s32(p);
		msg["cy"] = (int64_t)b.s32(p + 4);
		msg["parts"] = (int64_t)b.u32(p + 8);
		msg["rs"] = (int64_t)b.u32(p + 12);
		msg["rv"] = (int64_t)b.u32(p + 16);
		msg["n"] = (int64_t)b.u32(p + 20);
		Block t = block_at(b, p + 24, end);
		if (!t.ok || t.next != end || t.count % 2 != 0) {
			return none;
		}
		msg["tiles"] = block_array(b, t);
		return msg;
	}
	if (kind == KIND_ENTS) {
		if (p + 16 > end) {
			return none;
		}
		msg["t"] = "ents";
		msg["cx"] = (int64_t)b.s32(p);
		msg["cy"] = (int64_t)b.s32(p + 4);
		msg["part"] = (int64_t)b.u32(p + 8);
		msg["parts"] = (int64_t)b.u32(p + 12);
		Block recs = block_at(b, p + 16, end);
		if (!recs.ok) {
			return none;
		}
		Block xi = block_at(b, recs.next, end);
		if (!xi.ok || xi.next + 4 > end) {
			return none;
		}
		p = xi.next;
		int64_t n = b.u32(p);
		p += 4;
		if (p + n != end || recs.count % ENT_STRIDE != 0) {
			return none;
		}
		int64_t count = recs.count / ENT_STRIDE;
		for (int64_t j = 0; j < xi.count; j++) {
			int64_t v = num_at(b, xi, j);
			if (v < 0 || v >= count) {
				return none;
			}
		}
		if ((n == 0) != (xi.count == 0)) {
			return none;
		}
		msg["e"] = block_array(b, recs);
		msg["xi"] = block_array(b, xi);
		if (n > 0) {
			msg["xt"] = text_of(b.d + p, end - p);
		}
		return msg;
	}
	if (kind == KIND_ST) {
		msg["t"] = "st";
		static const char *keys[3] = { "l", "lc", "ao" };
		for (int j = 0; j < 3; j++) {
			Block k = block_at(b, p, end);
			if (!k.ok || k.count % 2 != 0) {
				return none;
			}
			p = k.next;
			if (j == 0 || k.count != 0) {
				msg[keys[j]] = block_array(b, k);
			}
		}
		return p == end ? msg : none;
	}
	if (p + 12 > end) {
		return none;
	}
	msg["t"] = "ih";
	msg["part"] = (int64_t)b.u32(p);
	msg["parts"] = (int64_t)b.u32(p + 4);
	uint32_t period = b.u32(p + 8);
	if (period > 0) {
		msg["p"] = (int64_t)period;
	}
	Block h = block_at(b, p + 12, end);
	if (!h.ok || h.next != end || h.count % IH_STRIDE != 0) {
		return none;
	}
	msg["l"] = block_array(b, h);
	return msg;
}

Dictionary read_rb(const Buf &b, int flags, int64_t start, int64_t end) {
	Dictionary msg, none;
	int64_t p = start;
	if (p + 4 > end) {
		return none;
	}
	msg["t"] = "rb";
	msg["k"] = (int64_t)b.u32(p);
	p += 4;
	if (flags & FLAG_RELIABLE) {
		if (p + 4 > end) {
			return none;
		}
		msg["r"] = (int64_t)b.u32(p);
		p += 4;
	}
	if (p + 20 > end) {
		return none;
	}
	msg["part"] = (int64_t)b.u32(p);
	msg["parts"] = (int64_t)b.u32(p + 4);
	msg["p"] = (int64_t)b.u32(p + 8);
	msg["sm"] = (int64_t)b.u32(p + 12);
	uint32_t snap = b.u32(p + 16);
	if (snap != 0) {
		msg["snap"] = (int64_t)snap;
	}
	Block u = block_at(b, p + 20, end);
	if (!u.ok) {
		return none;
	}
	Block g = block_at(b, u.next, end);
	if (!g.ok || g.next != end) {
		return none;
	}
	if (u.count % RB_STRIDE != 0) {
		return none;
	}
	msg["u"] = block_array(b, u);
	if (g.count != 0) {
		msg["g"] = block_array(b, g);
	}
	return msg;
}

// A `lod` run list (lod_cells): its numbers read as LodChunk._is_num + float() do. A list of another type
// has no numbers (Wire.array: []).
struct LodList {
	const int32_t *p32 = nullptr;
	const int64_t *p64 = nullptr;
	const Array *arr = nullptr;
	int64_t size = 0;
	// false for a non-number (or a float that isn't finite), as LodChunk._is_num.
	bool num(int64_t i, double &out) const {
		if (p32) {
			out = (double)p32[i];
			return true;
		}
		if (p64) {
			out = (double)p64[i];
			return true;
		}
		const Variant &v = (*arr)[i];
		Variant::Type t = v.get_type();
		if (t == Variant::INT) {
			out = (double)(int64_t)v;
			return true;
		}
		if (t == Variant::FLOAT) {
			out = (double)v;
			return std::isfinite(out);
		}
		return false;
	}
};

void lod_list_of(const Variant &v, LodList &l, PackedInt32Array &k32, PackedInt64Array &k64, Array &ka) {
	switch (v.get_type()) {
		case Variant::PACKED_INT32_ARRAY:
			k32 = v;
			l.p32 = k32.ptr();
			l.size = k32.size();
			break;
		case Variant::PACKED_INT64_ARRAY:
			k64 = v;
			l.p64 = k64.ptr();
			l.size = k64.size();
			break;
		case Variant::ARRAY:
			ka = v;
			l.arr = &ka;
			l.size = ka.size();
			break;
		default:
			break;
	}
}

static bool variant_to_i64(const Variant &v, int64_t &out) {
	Variant::Type t = v.get_type();
	if (t == Variant::INT) {
		out = (int64_t)v;
		return true;
	}
	if (t == Variant::FLOAT) {
		double d = (double)v;
		if (!std::isfinite(d)) {
			return false;
		}
		out = (int64_t)d;
		return true;
	}
	return false;
}

static int64_t variant_to_int_or(const Variant &v, int64_t def) {
	Variant::Type t = v.get_type();
	if (t == Variant::INT) {
		return (int64_t)v;
	}
	if (t == Variant::FLOAT) {
		double d = (double)v;
		if (std::isfinite(d) && std::abs(d) < 9.0e18) {
			return (int64_t)d;
		}
	}
	return def;
}

// Sanitizes raw UTF-8 packet bytes into valid UTF-8 (stopping at NUL and replacing invalid sequences
// with '?'), matching text_of(). Zero-copy when input is pure ASCII without NUL.
static void sanitize_utf8_bytes(const uint8_t *p, int64_t n, std::vector<uint8_t> &scratch,
		const uint8_t *&out_ptr, int64_t &out_len, bool &out_ascii) {
	int64_t len = 0;
	bool ascii = true;
	while (len < n && p[len] != 0) {
		if (p[len] >= 0x80) {
			ascii = false;
		}
		len++;
	}
	if (ascii) {
		out_ptr = p;
		out_len = len;
		out_ascii = true;
		return;
	}
	scratch.assign(p, p + n);
	int64_t i = 0;
	while (i < n) {
		int b = p[i];
		if (b < 0x80) {
			i++;
			continue;
		}
		int need = 0, lo = 0x80, hi = 0xBF;
		if (b >= 0xC2 && b <= 0xDF) {
			need = 1;
		} else if (b == 0xE0) {
			need = 2;
			lo = 0xA0;
		} else if (b >= 0xE1 && b <= 0xEF) {
			need = 2;
			if (b == 0xED) {
				hi = 0x9F;
			}
		} else if (b == 0xF0) {
			need = 3;
			lo = 0x90;
		} else if (b >= 0xF1 && b <= 0xF3) {
			need = 3;
		} else if (b == 0xF4) {
			need = 3;
			hi = 0x8F;
		}
		bool ok = need > 0 && i + need < n;
		if (ok) {
			for (int k = 0; k < need; k++) {
				int c = p[i + 1 + k];
				if (c < (k == 0 ? lo : 0x80) || c > (k == 0 ? hi : 0xBF)) {
					ok = false;
					break;
				}
			}
		}
		if (ok) {
			i += need + 1;
			continue;
		}
		scratch[(size_t)i] = 0x3F;
		i++;
	}
	int64_t l2 = 0;
	while (l2 < n && scratch[(size_t)l2] != 0) {
		l2++;
	}
	out_ptr = scratch.data();
	out_len = l2;
	out_ascii = false;
}

static int hex_val(uint8_t c) {
	if (c >= '0' && c <= '9') {
		return c - '0';
	}
	if (c >= 'a' && c <= 'f') {
		return 10 + (c - 'a');
	}
	if (c >= 'A' && c <= 'F') {
		return 10 + (c - 'A');
	}
	return -1;
}

static void append_utf8_cp(std::string &out, uint32_t cp) {
	if (cp <= 0x7Fu) {
		out.push_back((char)cp);
	} else if (cp <= 0x7FFu) {
		out.push_back((char)(0xC0u | (cp >> 6)));
		out.push_back((char)(0x80u | (cp & 0x3Fu)));
	} else if (cp <= 0xFFFFu) {
		out.push_back((char)(0xE0u | (cp >> 12)));
		out.push_back((char)(0x80u | ((cp >> 6) & 0x3Fu)));
		out.push_back((char)(0x80u | (cp & 0x3Fu)));
	} else if (cp <= 0x10FFFFu) {
		out.push_back((char)(0xF0u | (cp >> 18)));
		out.push_back((char)(0x80u | ((cp >> 12) & 0x3Fu)));
		out.push_back((char)(0x80u | ((cp >> 6) & 0x3Fu)));
		out.push_back((char)(0x80u | (cp & 0x3Fu)));
	}
}

struct StringCacheSlot {
	uint64_t w0 = 0;
	uint64_t w1 = 0;
	int len = 0;
	String str;
};

// Single-pass RFC 8259 JSON parser with native Lua non-finite number repair (inf -> 1e18,
// -inf -> -1e18, nan/-nan -> 0.0 inside objects/arrays).
struct JsonParser {
	static constexpr int MAX_DEPTH = 512;
	const uint8_t *p = nullptr;
	int64_t len = 0;
	int64_t at = 0;
	bool had_non_finite = false;
	int64_t first_non_finite_at = -1;
	std::string str_buf;
	StringCacheSlot *str_cache = nullptr;

	void skip_ws() {
		while (at < len) {
			uint8_t c = p[at];
			if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
				at++;
			} else {
				break;
			}
		}
	}

	bool is_ident_tail(int64_t idx) const {
		if (idx >= len) {
			return false;
		}
		uint8_t c = p[idx];
		return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
	}

	bool parse_hex4(uint32_t &out) {
		if (at + 4 > len) {
			return false;
		}
		uint32_t v = 0;
		for (int i = 0; i < 4; i++) {
			int d = hex_val(p[at + i]);
			if (d < 0) {
				return false;
			}
			v = (v << 4) | (uint32_t)d;
		}
		at += 4;
		out = v;
		return true;
	}

	bool parse_string(String &out) {
		if (at >= len || p[at] != '"') {
			return false;
		}
		at++;
		int64_t start = at;
		while (at < len) {
			uint8_t c = p[at];
			if (c == '"') {
				int64_t slen = at - start;
				at++;
				if (slen == 0) {
					out = String();
				} else if (str_cache != nullptr && slen <= 16) {
					uint64_t w0 = 0, w1 = 0;
					std::memcpy(&w0, p + start, (size_t)std::min<int64_t>(slen, 8));
					if (slen > 8) {
						std::memcpy(&w1, p + start + 8, (size_t)(slen - 8));
					}
					uint64_t h = w0 ^ (w0 >> 23) ^ (w1 * 0x9e3779b97f4a7c15ULL) ^ (uint64_t)slen;
					StringCacheSlot &slot = str_cache[h & 63u];
					if (slot.len == (int)slen && slot.w0 == w0 && slot.w1 == w1) {
						out = slot.str;
					} else {
						out = String::utf8((const char *)(p + start), (int)slen);
						slot.w0 = w0;
						slot.w1 = w1;
						slot.len = (int)slen;
						slot.str = out;
					}
				} else {
					out = String::utf8((const char *)(p + start), (int)slen);
				}
				return true;
			}
			if (c == '\\') {
				break;
			}
			if (c < 0x20) {
				return false;
			}
			at++;
		}
		if (at >= len) {
			return false;
		}
		str_buf.assign((const char *)(p + start), (size_t)(at - start));
		while (at < len) {
			uint8_t c = p[at];
			if (c == '"') {
				at++;
				out = str_buf.empty() ? String() : String::utf8(str_buf.data(), (int)str_buf.size());
				return true;
			}
			if (c < 0x20) {
				return false;
			}
			if (c != '\\') {
				int64_t run = at;
				while (at < len && p[at] != '"' && p[at] != '\\' && p[at] >= 0x20) {
					at++;
				}
				str_buf.append((const char *)(p + run), (size_t)(at - run));
				continue;
			}
			at++;
			if (at >= len) {
				return false;
			}
			uint8_t esc = p[at++];
			switch (esc) {
				case '"':
				case '\\':
				case '/':
					str_buf.push_back((char)esc);
					break;
				case 'b':
					str_buf.push_back('\b');
					break;
				case 'f':
					str_buf.push_back('\f');
					break;
				case 'n':
					str_buf.push_back('\n');
					break;
				case 'r':
					str_buf.push_back('\r');
					break;
				case 't':
					str_buf.push_back('\t');
					break;
				case 'u': {
					uint32_t cp = 0;
					if (!parse_hex4(cp)) {
						return false;
					}
					if (cp >= 0xD800u && cp <= 0xDBFFu) {
						if (at + 6 <= len && p[at] == '\\' && p[at + 1] == 'u') {
							int64_t save = at;
							at += 2;
							uint32_t cp2 = 0;
							if (!parse_hex4(cp2)) {
								return false;
							}
							if (cp2 >= 0xDC00u && cp2 <= 0xDFFFu) {
								cp = 0x10000u + (((cp - 0xD800u) << 10) | (cp2 - 0xDC00u));
							} else {
								at = save;
								cp = 0xFFFDu;
							}
						} else {
							cp = 0xFFFDu;
						}
					} else if (cp >= 0xDC00u && cp <= 0xDFFFu) {
						cp = 0xFFFDu;
					}
					append_utf8_cp(str_buf, cp);
					break;
				}
				default:
					return false;
			}
		}
		return false;
	}

	bool parse_number(Variant &out) {
		int64_t start = at;
		bool neg = false;
		if (p[at] == '-') {
			neg = true;
			at++;
		}
		if (at >= len) {
			return false;
		}
		uint64_t mant = 0;
		int digits = 0;
		if (p[at] == '0') {
			at++;
			digits = 1;
			if (at < len && p[at] >= '0' && p[at] <= '9') {
				return false;
			}
		} else if (p[at] >= '1' && p[at] <= '9') {
			while (at < len && p[at] >= '0' && p[at] <= '9') {
				if (digits < 15) {
					mant = mant * 10 + (uint64_t)(p[at] - '0');
				}
				digits++;
				at++;
			}
		} else {
			return false;
		}
		bool has_frac = false;
		int frac_digits = 0;
		if (at < len && p[at] == '.') {
			has_frac = true;
			at++;
			if (at >= len || p[at] < '0' || p[at] > '9') {
				return false;
			}
			while (at < len && p[at] >= '0' && p[at] <= '9') {
				if (digits < 15) {
					mant = mant * 10 + (uint64_t)(p[at] - '0');
					frac_digits++;
				}
				digits++;
				at++;
			}
		}
		bool has_exp = false;
		if (at < len && (p[at] == 'e' || p[at] == 'E')) {
			has_exp = true;
			at++;
			if (at < len && (p[at] == '+' || p[at] == '-')) {
				at++;
			}
			if (at >= len || p[at] < '0' || p[at] > '9') {
				return false;
			}
			while (at < len && p[at] >= '0' && p[at] <= '9') {
				at++;
			}
		}
		if (!has_exp && digits <= 15) {
			static constexpr double POW10[16] = {
				1.0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7,
				1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15
			};
			double val = has_frac ? ((double)mant / POW10[frac_digits]) : (double)mant;
			if (neg) {
				val = -val;
			}
			out = val;
			return true;
		}
		int64_t tok_len = at - start;
		char stack_buf[128];
		std::string heap_buf;
		const char *cstr = nullptr;
		if (tok_len < (int64_t)sizeof(stack_buf)) {
			std::memcpy(stack_buf, p + start, (size_t)tok_len);
			stack_buf[tok_len] = '\0';
			cstr = stack_buf;
		} else {
			heap_buf.assign((const char *)(p + start), (size_t)tok_len);
			cstr = heap_buf.c_str();
		}
		out = std::strtod(cstr, nullptr);
		return true;
	}

	bool parse_object(Variant &out, int depth) {
		if (depth > MAX_DEPTH) {
			return false;
		}
		at++; // '{'
		skip_ws();
		Dictionary dict;
		if (at < len && p[at] == '}') {
			at++;
			out = dict;
			return true;
		}
		while (true) {
			skip_ws();
			String key;
			if (!parse_string(key)) {
				return false;
			}
			skip_ws();
			if (at >= len || p[at] != ':') {
				return false;
			}
			at++;
			skip_ws();
			Variant val;
			if (!parse_value(val, depth)) {
				return false;
			}
			dict[key] = val;
			skip_ws();
			if (at >= len) {
				return false;
			}
			if (p[at] == ',') {
				at++;
				continue;
			}
			if (p[at] == '}') {
				at++;
				out = dict;
				return true;
			}
			return false;
		}
	}

	bool parse_array(Variant &out, int depth) {
		if (depth > MAX_DEPTH) {
			return false;
		}
		at++; // '['
		skip_ws();
		Array arr;
		if (at < len && p[at] == ']') {
			at++;
			out = arr;
			return true;
		}
		while (true) {
			skip_ws();
			Variant val;
			if (!parse_value(val, depth)) {
				return false;
			}
			arr.append(val);
			skip_ws();
			if (at >= len) {
				return false;
			}
			if (p[at] == ',') {
				at++;
				continue;
			}
			if (p[at] == ']') {
				at++;
				out = arr;
				return true;
			}
			return false;
		}
	}

	bool parse_value(Variant &out, int depth) {
		if (depth > MAX_DEPTH || at >= len) {
			return false;
		}
		uint8_t c = p[at];
		switch (c) {
			case '{':
				return parse_object(out, depth + 1);
			case '[':
				return parse_array(out, depth + 1);
			case '"': {
				String s;
				if (!parse_string(s)) {
					return false;
				}
				out = s;
				return true;
			}
			case 't':
				if (at + 4 <= len && std::memcmp(p + at, "true", 4) == 0) {
					at += 4;
					out = true;
					return true;
				}
				return false;
			case 'f':
				if (at + 5 <= len && std::memcmp(p + at, "false", 5) == 0) {
					at += 5;
					out = false;
					return true;
				}
				return false;
			case 'n':
				if (at + 4 <= len && std::memcmp(p + at, "null", 4) == 0) {
					at += 4;
					out = Variant();
					return true;
				}
				if (depth > 0 && at + 3 <= len && std::memcmp(p + at, "nan", 3) == 0 && !is_ident_tail(at + 3)) {
					if (first_non_finite_at < 0) {
						first_non_finite_at = at;
					}
					at += 3;
					had_non_finite = true;
					out = 0.0;
					return true;
				}
				return false;
			case 'i':
				if (depth > 0 && at + 3 <= len && std::memcmp(p + at, "inf", 3) == 0 && !is_ident_tail(at + 3)) {
					if (first_non_finite_at < 0) {
						first_non_finite_at = at;
					}
					at += 3;
					had_non_finite = true;
					out = 1e18;
					return true;
				}
				return false;
			case '-':
				if (depth > 0 && at + 4 <= len && std::memcmp(p + at, "-inf", 4) == 0 && !is_ident_tail(at + 4)) {
					if (first_non_finite_at < 0) {
						first_non_finite_at = at;
					}
					at += 4;
					had_non_finite = true;
					out = -1e18;
					return true;
				}
				if (depth > 0 && at + 4 <= len && std::memcmp(p + at, "-nan", 4) == 0 && !is_ident_tail(at + 4)) {
					if (first_non_finite_at < 0) {
						first_non_finite_at = at;
					}
					at += 4;
					had_non_finite = true;
					out = 0.0;
					return true;
				}
				return parse_number(out);
			default:
				if (c >= '0' && c <= '9') {
					return parse_number(out);
				}
				return false;
		}
	}

	bool parse_root(Variant &out) {
		skip_ws();
		if (at >= len) {
			return false;
		}
		if (!parse_value(out, 0)) {
			return false;
		}
		skip_ws();
		return at == len;
	}
};

static Dictionary make_json_result(bool ok, const Variant &data, bool had_non_finite) {
	Dictionary out;
	out["ok"] = ok;
	out["data"] = data;
	out["had_non_finite"] = had_non_finite;
	return out;
}

static int64_t utf8_char_count(const uint8_t *p, int64_t n, bool ascii) {
	if (ascii) {
		return n;
	}
	int64_t count = 0;
	for (int64_t i = 0; i < n; i++) {
		if ((p[i] & 0xC0) != 0x80) {
			count++;
		}
	}
	return count;
}

// `pb` (wire version 11, belt_playback.lua): k u32; e, on, part, parts u8; the counts of items, lanes and gone lanes u32;
// items (uid u32, item id u16, stack u8); gone lanes' keys u48; lanes (key u48, count u8, then uid u32, place u16 an item);
// the qualities as JSON text to the end. n, l and d as JSON has them, packed.
Dictionary read_pb(const Buf &b, int64_t start, int64_t end) {
	Dictionary msg, none;
	if (start + 20 > end) {
		return none;
	}
	const int64_t items = b.u32(start + 8), lanes = b.u32(start + 12), gone = b.u32(start + 16);
	int64_t p = start + 20;
	if (p + items * 7 + gone * 6 + lanes * 7 > end) {
		return none;
	}
	auto u16 = [&](int64_t at) { return (int64_t)b.d[at] | (int64_t)b.d[at + 1] << 8; };
	auto u48 = [&](int64_t at) { return (int64_t)b.u32(at) | u16(at + 4) << 32; };
	PackedInt64Array n, l, d;
	n.resize(items * 3);
	int64_t *w = n.ptrw();
	for (int64_t i = 0; i < items; i++, p += 7) {
		*w++ = b.u32(p);
		*w++ = u16(p + 4);
		*w++ = b.d[p + 6];
	}
	d.resize(gone);
	w = d.ptrw();
	for (int64_t i = 0; i < gone; i++, p += 6) {
		*w++ = u48(p);
	}
	int64_t q = p, total = 0;
	for (int64_t i = 0; i < lanes; i++) {
		if (q + 7 > end || q + 7 + 6 * (int64_t)b.d[q + 6] > end) {
			return none;
		}
		total += 2 + 2 * (int64_t)b.d[q + 6];
		q += 7 + 6 * (int64_t)b.d[q + 6];
	}
	l.resize(total);
	w = l.ptrw();
	for (int64_t i = 0; i < lanes; i++) {
		const int count = b.d[p + 6];
		*w++ = u48(p);
		*w++ = count;
		p += 7;
		for (int j = 0; j < count; j++, p += 6) {
			*w++ = b.u32(p);
			*w++ = u16(p + 4);
		}
	}
	msg["t"] = "pb";
	msg["k"] = (int64_t)b.u32(start);
	msg["e"] = (int64_t)b.d[start + 4];
	msg["on"] = (int64_t)b.d[start + 5];
	msg["part"] = (int64_t)b.d[start + 6];
	msg["parts"] = (int64_t)b.d[start + 7];
	msg["n"] = n;
	msg["l"] = l;
	msg["d"] = d;
	if (p < end) {
		JsonParser parser;
		parser.p = b.d + p;
		parser.len = end - p;
		Variant qu;
		if (!parser.parse_root(qu) || qu.get_type() != Variant::ARRAY) {
			return none;
		}
		msg["qu"] = qu;
	}
	return msg;
}

// `mst`: k, r, a count (u32 each), then unit u32, status u8, second byte u8 a machine: [unit, status + 256 * second, ...].
Dictionary read_mst(const Buf &b, int64_t start, int64_t end) {
	Dictionary msg;
	if (start + 12 > end) {
		return msg;
	}
	const int64_t n = b.u32(start + 8);
	if (end - start != 12 + 6 * n) {
		return msg;
	}
	PackedInt64Array l;
	l.resize(2 * n);
	int64_t *w = l.ptrw();
	for (int64_t p = start + 12; p < end; p += 6) {
		*w++ = b.u32(p);
		*w++ = b.d[p + 4] | (b.d[p + 5] << 8);
	}
	msg["t"] = "mst";
	msg["k"] = (int64_t)b.u32(start);
	msg["r"] = (int64_t)b.u32(start + 4);
	msg["l"] = l;
	return msg;
}

} // namespace

Array WireDecodeNative::read(const PackedByteArray &packet, int max_version) {
	Array entries;
	PackedInt32Array lengths;
	int64_t dg = -1;
	Buf b{ packet.ptr(), packet.size() };
	int64_t size = b.size;
	auto result = [&](int bad) {
		Array r;
		r.append(entries);
		r.append(lengths);
		r.append(dg);
		r.append(bad);
		return r;
	};
	if (size < 2 || b.d[0] != WIRE_MAGIC || b.d[1] < 1 || b.d[1] > max_version) {
		return result(1);
	}
	int version = b.d[1];
	int64_t at = 2;
	while (at < size) {
		if (at + 6 > size) {
			return result(1);
		}
		int kind = b.d[at];
		int flags = b.d[at + 1];
		int64_t start = at + 6;
		int64_t end = start + b.u32(at + 2);
		if (end > size) {
			return result(1);
		}
		if (kind == KIND_JSON) {
			entries.append(text_of(b.d + start, end - start));
			lengths.append((int32_t)(end - start));
		} else if (kind == KIND_DG) {
			if (end - start != 12) {
				return result(1);
			}
			dg = b.u32(start);
		} else {
			// Construct directly. godot-cpp 4.5 move assignment leaks the
			// destination Dictionary, even when it was initially empty.
			const Dictionary msg = [&]() -> Dictionary {
				if (kind >= KIND_CHUNK && kind <= KIND_IH) {
					return read_v3(b, kind, flags, start, end);
				}
				switch (kind) {
					case KIND_RB: return read_rb(b, flags, start, end);
					case KIND_PB: return flags ? Dictionary() : read_pb(b, start, end);
					case KIND_MST: return flags == FLAG_RELIABLE ? read_mst(b, start, end) : Dictionary();
					case KIND_BS: return read_bs(b, flags, start, end, version);
					case KIND_BFAR: return read_bfar(b, start, end);
					case KIND_MV: return read_mv(b, flags, start, end);
					default: return Dictionary();
				}
			}();
			if (msg.is_empty()) {
				return result(1);
			}
			entries.append(msg);
			lengths.append((int32_t)(end - start));
		}
		at = end;
	}
	return result(0);
}

String WireDecodeNative::packet_text(const PackedByteArray &packet) {
	return text_of(packet.ptr(), packet.size());
}

Array WireDecodeNative::lod_cells(const Variant &tl, const Variant &el, int total) {
	Array none;
	if (total <= 0) {
		return none;
	}
	PackedInt32Array k32a, k32b;
	PackedInt64Array k64a, k64b;
	Array kaa, kab;
	LodList t, e;
	lod_list_of(tl, t, k32a, k64a, kaa);
	lod_list_of(el, e, k32b, k64b, kab);
	// Tiles: [tile, count, ...].
	if (t.size <= 0 || t.size % 2 != 0) {
		return none;
	}
	PackedInt32Array tiles;
	tiles.resize(total);
	int32_t *tp = tiles.ptrw();
	int64_t pos = 0;
	for (int64_t i = 0; i < t.size; i += 2) {
		double tid_f, cnt_f;
		if (!t.num(i, tid_f) || !t.num(i + 1, cnt_f)) {
			return none;
		}
		if (tid_f < 0.0 || tid_f > 2147483647.0 || cnt_f <= 0.0 || cnt_f > (double)(total - pos)) {
			return none;
		}
		int32_t tid = (int32_t)(int64_t)tid_f;
		int64_t cnt = (int64_t)cnt_f;
		for (int64_t k = 0; k < cnt; k++) {
			tp[pos++] = tid;
		}
	}
	if (pos != total) {
		return none;
	}
	// Entities: [proto, flags, count, ...].
	if (e.size <= 0 || e.size % 3 != 0) {
		return none;
	}
	PackedInt32Array protos;
	PackedByteArray flags;
	protos.resize(total);
	flags.resize(total);
	int32_t *pp = protos.ptrw();
	uint8_t *fp = flags.ptrw();
	pos = 0;
	for (int64_t i = 0; i < e.size; i += 3) {
		double pid_f, flg_f, cnt_f;
		if (!e.num(i, pid_f) || !e.num(i + 1, flg_f) || !e.num(i + 2, cnt_f)) {
			return none;
		}
		if (pid_f < 0.0 || pid_f > 2147483647.0 || flg_f < 0.0 || flg_f > 255.0 || cnt_f <= 0.0 ||
				cnt_f > (double)(total - pos)) {
			return none;
		}
		int32_t pid = (int32_t)(int64_t)pid_f;
		uint8_t flg = (uint8_t)(int64_t)flg_f;
		int64_t cnt = (int64_t)cnt_f;
		for (int64_t k = 0; k < cnt; k++) {
			pp[pos] = pid;
			fp[pos] = flg;
			pos++;
		}
	}
	if (pos != total) {
		return none;
	}
	Array out;
	out.append(tiles);
	out.append(protos);
	out.append(flags);
	return out;
}

namespace {
// int(Variant) as GDScript reads a number out of a run list or palette: int as is, float truncated (not
// finite -> 0), anything else 0.
inline int64_t gd_int(const Variant &v) {
	switch (v.get_type()) {
		case Variant::INT:
			return (int64_t)v;
		case Variant::FLOAT: {
			double d = (double)v;
			if (!std::isfinite(d) || d > 9.2e18 || d < -9.2e18) {
				return 0;
			}
			return (int64_t)d;
		}
		default:
			return 0;
	}
}
// A list (Array, PackedInt32Array or PackedInt64Array) read by index.
struct NumList {
	PackedInt32Array a32;
	PackedInt64Array a64;
	Array arr;
	int kind = 0; // 1 p32, 2 p64, 3 Array
	int64_t size = 0;
	explicit NumList(const Variant &v) {
		switch (v.get_type()) {
			case Variant::PACKED_INT32_ARRAY:
				a32 = v;
				kind = 1;
				size = a32.size();
				break;
			case Variant::PACKED_INT64_ARRAY:
				a64 = v;
				kind = 2;
				size = a64.size();
				break;
			case Variant::ARRAY:
				arr = v;
				kind = 3;
				size = arr.size();
				break;
			default:
				break;
		}
	}
	int64_t at(int64_t i) const {
		return kind == 1 ? (int64_t)a32[i] : kind == 2 ? a64[i] : gd_int(arr[i]);
	}
};
} // namespace

PackedByteArray WireDecodeNative::chart_pixels(int n, const Array &pal, const Variant &px) {
	PackedByteArray data;
	if (n <= 0 || n > 4096) {
		return data;
	}
	int64_t pn = pal.size();
	std::vector<uint8_t> colours((size_t)pn * 3, 0);
	std::vector<uint8_t> known((size_t)pn, 0);
	for (int64_t k = 0; k < pn; k++) {
		const Variant &row = pal[k];
		if (row.get_type() != Variant::ARRAY) {
			continue;
		}
		Array c = row;
		if (c.size() >= 3) {
			colours[k * 3] = (uint8_t)gd_int(c[0]);
			colours[k * 3 + 1] = (uint8_t)gd_int(c[1]);
			colours[k * 3 + 2] = (uint8_t)gd_int(c[2]);
			known[k] = 1;
		}
	}
	data.resize((int64_t)n * n * 3);
	data.fill(0);
	uint8_t *dp = data.ptrw();
	NumList l(px);
	int64_t cnt = std::min<int64_t>(l.size, (int64_t)n * n);
	for (int64_t i = 0; i < cnt; i++) {
		int64_t k = l.at(i);
		if (k >= 0 && k < pn && known[k]) {
			dp[i * 3] = colours[k * 3];
			dp[i * 3 + 1] = colours[k * 3 + 1];
			dp[i * 3 + 2] = colours[k * 3 + 2];
		}
	}
	return data;
}

PackedInt32Array WireDecodeNative::tiles_from_runs(const Variant &rle, int chunk_size) {
	PackedInt32Array empty;
	if (chunk_size <= 0 || chunk_size > 4096) {
		return empty;
	}
	int64_t total = (int64_t)chunk_size * (int64_t)chunk_size;
	PackedInt32Array k32;
	PackedInt64Array k64;
	Array ka;
	LodList list;
	lod_list_of(rle, list, k32, k64, ka);
	Variant::Type vt = rle.get_type();
	if (vt != Variant::PACKED_INT32_ARRAY && vt != Variant::PACKED_INT64_ARRAY && vt != Variant::ARRAY) {
		return empty;
	}
	if (list.arr != nullptr) {
		for (int64_t i = 0; i < list.size; i++) {
			int64_t tmp = 0;
			if (!variant_to_i64((*list.arr)[i], tmp)) {
				return empty;
			}
		}
	}
	PackedInt32Array ids;
	ids.resize((int)total);
	int32_t *ptr = ids.ptrw();
	memset(ptr, 0, (size_t)total * sizeof(int32_t));
	int64_t i = 0;
	int64_t pos = 0;
	while (i + 1 < list.size && pos < total) {
		int64_t id64 = 0;
		int64_t cnt = 0;
		if (list.p32) {
			id64 = list.p32[i];
			cnt = list.p32[i + 1];
		} else if (list.p64) {
			id64 = list.p64[i];
			cnt = list.p64[i + 1];
		} else {
			variant_to_i64((*list.arr)[i], id64);
			variant_to_i64((*list.arr)[i + 1], cnt);
		}
		int32_t id = (int32_t)id64;
		if (cnt > total - pos) {
			cnt = total - pos;
		}
		for (int64_t k = 0; k < cnt; k++) {
			ptr[pos++] = id;
		}
		i += 2;
	}
	return ids;
}

PackedByteArray WireDecodeNative::chart_rgb(int n, const Array &pal, const Array &px) {
	PackedByteArray empty;
	if (n <= 0 || n > 1024 || px.size() != (int64_t)n * (int64_t)n) {
		return empty;
	}
	int64_t pal_n = pal.size();
	std::vector<uint8_t> colours((size_t)pal_n * 3, 0);
	std::vector<uint8_t> known((size_t)pal_n, 0);
	for (int64_t k = 0; k < pal_n; k++) {
		const Variant &entry = pal[k];
		if (entry.get_type() != Variant::ARRAY) {
			continue;
		}
		Array c = entry;
		if (c.size() >= 3) {
			int64_t r = 0, g = 0, b = 0;
			if (!variant_to_i64(c[0], r) || !variant_to_i64(c[1], g) || !variant_to_i64(c[2], b)) {
				return empty;
			}
			colours[(size_t)k * 3] = (uint8_t)r;
			colours[(size_t)k * 3 + 1] = (uint8_t)g;
			colours[(size_t)k * 3 + 2] = (uint8_t)b;
			known[(size_t)k] = 1;
		}
	}
	int64_t px_n = px.size();
	PackedByteArray data;
	data.resize((int)(px_n * 3));
	uint8_t *dp = data.ptrw();
	memset(dp, 0, (size_t)px_n * 3);
	for (int64_t i = 0; i < px_n; i++) {
		int64_t k = 0;
		if (!variant_to_i64(px[i], k)) {
			return empty;
		}
		if (k >= 0 && k < pal_n && known[(size_t)k] == 1) {
			dp[i * 3] = colours[(size_t)k * 3];
			dp[i * 3 + 1] = colours[(size_t)k * 3 + 1];
			dp[i * 3 + 2] = colours[(size_t)k * 3 + 2];
		}
	}
	return data;
}

Dictionary WireDecodeNative::parse_json_packet(const String &text) {
	CharString utf8 = text.utf8();
	const char *raw = utf8.get_data();
	int64_t len = (int64_t)utf8.length();
	if (raw == nullptr || len <= 0) {
		return make_json_result(false, Variant(), false);
	}
	JsonParser parser;
	parser.p = (const uint8_t *)raw;
	parser.len = len;
	Variant data;
	if (!parser.parse_root(data)) {
		return make_json_result(false, Variant(), false);
	}
	return make_json_result(true, data, parser.had_non_finite);
}

Dictionary WireDecodeNative::parse_json_bytes(const PackedByteArray &packet) {
	int64_t size = packet.size();
	if (size <= 0) {
		return make_json_result(false, Variant(), false);
	}
	std::vector<uint8_t> scratch;
	const uint8_t *ptr = nullptr;
	int64_t len = 0;
	bool ascii = true;
	sanitize_utf8_bytes(packet.ptr(), size, scratch, ptr, len, ascii);
	if (len <= 0) {
		return make_json_result(false, Variant(), false);
	}
	JsonParser parser;
	parser.p = ptr;
	parser.len = len;
	Variant data;
	if (!parser.parse_root(data)) {
		return make_json_result(false, Variant(), false);
	}
	return make_json_result(true, data, parser.had_non_finite);
}

static String utf8_snip(const uint8_t *line_ptr, int64_t line_len, int64_t nf_at) {
	int64_t a = std::max<int64_t>(0, nf_at - 120);
	while (a < line_len && (line_ptr[a] & 0xC0) == 0x80) {
		a++;
	}
	int64_t b = std::min<int64_t>(line_len, a + 160);
	while (b > a && b < line_len && (line_ptr[b] & 0xC0) == 0x80) {
		b--;
	}
	return (b > a) ? String::utf8((const char *)(line_ptr + a), (int)(b - a)) : String();
}

Array WireDecodeNative::parse_json_datagram(const PackedByteArray &packet) {
	Array msgs;
	PackedInt32Array lengths;
	int64_t bad = 0;
	int64_t dg = -1;
	Array bad_samples;
	int64_t size = packet.size();
	if (size > 0) {
		std::vector<uint8_t> scratch;
		const uint8_t *ptr = nullptr;
		int64_t len = 0;
		bool ascii = true;
		sanitize_utf8_bytes(packet.ptr(), size, scratch, ptr, len, ascii);
		int64_t pos = 0;
		StringCacheSlot cache_slots[64];
		JsonParser parser;
		parser.str_cache = cache_slots;
		while (pos < len) {
			const void *nl_ptr = std::memchr(ptr + pos, '\n', (size_t)(len - pos));
			int64_t nl = nl_ptr ? (int64_t)((const uint8_t *)nl_ptr - ptr) : len;
			int64_t line_len = nl - pos;
			const uint8_t *line_ptr = ptr + pos;
			pos = (nl < len) ? (nl + 1) : len;
			if (line_len <= 0) {
				continue;
			}
			parser.p = line_ptr;
			parser.len = line_len;
			parser.at = 0;
			parser.had_non_finite = false;
			parser.first_non_finite_at = -1;
			Variant data;
			if (!parser.parse_root(data)) {
				continue;
			}
			if (parser.had_non_finite) {
				bad++;
			}
			if (data.get_type() == Variant::DICTIONARY) {
				Dictionary d = data;
				Variant t_v = d.get("t", Variant());
				if (t_v.get_type() == Variant::STRING && (String)t_v == "dg") {
					dg = variant_to_int_or(d.get("n", Variant()), -1);
					continue;
				}
				if (parser.had_non_finite) {
					String kind = (t_v.get_type() == Variant::STRING) ? (String)t_v : String("?");
					Array sample;
					sample.append(kind);
					sample.append(utf8_snip(line_ptr, line_len, std::max<int64_t>(0, parser.first_non_finite_at)));
					bad_samples.append(sample);
				}
				msgs.append(d);
				lengths.append((int32_t)utf8_char_count(line_ptr, line_len, ascii));
			} else if (parser.had_non_finite) {
				Array sample;
				sample.append(String("?"));
				sample.append(utf8_snip(line_ptr, line_len, std::max<int64_t>(0, parser.first_non_finite_at)));
				bad_samples.append(sample);
			}
		}
	}
	Array out;
	out.append(msgs);
	out.append(lengths);
	out.append(bad);
	out.append(dg);
	out.append(bad_samples);
	return out;
}

int WireDecodeNative::ents_extras_status(const Dictionary &msg) {
	Dictionary d = msg;
	Variant xi_v = d.get("xi", PackedInt32Array());
	int64_t xi_size = -1;
	switch (xi_v.get_type()) {
		case Variant::PACKED_INT32_ARRAY: {
			PackedInt32Array a = xi_v;
			xi_size = a.size();
			break;
		}
		case Variant::PACKED_INT64_ARRAY: {
			PackedInt64Array a = xi_v;
			xi_size = a.size();
			break;
		}
		case Variant::ARRAY: {
			Array a = xi_v;
			xi_size = a.size();
			break;
		}
		default:
			break;
	}
	Variant text_v = d.get("xt", Variant());
	d.erase("xt");
	if (text_v.get_type() != Variant::STRING) {
		d["xe"] = Array();
		return (xi_size == 0) ? 1 : 0;
	}
	if (xi_size < 0) {
		return 0;
	}
	String text = text_v;
	CharString utf8 = text.utf8();
	const char *raw = utf8.get_data();
	int64_t len = (int64_t)utf8.length();
	if (raw == nullptr || len <= 0) {
		return 0;
	}
	JsonParser parser;
	parser.p = (const uint8_t *)raw;
	parser.len = len;
	Variant data;
	if (!parser.parse_root(data) || data.get_type() != Variant::ARRAY) {
		return 0;
	}
	Array arr = data;
	if ((int64_t)arr.size() != xi_size) {
		return 0;
	}
	d["xe"] = arr;
	return parser.had_non_finite ? 2 : 1;
}

bool WireDecodeNative::ents_extras(const Dictionary &msg) {
	return ents_extras_status(msg) != 0;
}

void WireDecodeNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("read", "packet", "max_version"), &WireDecodeNative::read);
	ClassDB::bind_method(D_METHOD("packet_text", "packet"), &WireDecodeNative::packet_text);
	ClassDB::bind_method(D_METHOD("parse_json_packet", "text"), &WireDecodeNative::parse_json_packet);
	ClassDB::bind_method(D_METHOD("parse_json_bytes", "packet"), &WireDecodeNative::parse_json_bytes);
	ClassDB::bind_method(D_METHOD("parse_json_datagram", "packet"), &WireDecodeNative::parse_json_datagram);
	ClassDB::bind_method(D_METHOD("ents_extras_status", "msg"), &WireDecodeNative::ents_extras_status);
	ClassDB::bind_method(D_METHOD("ents_extras", "msg"), &WireDecodeNative::ents_extras);
	ClassDB::bind_method(D_METHOD("lod_cells", "tl", "el", "total"), &WireDecodeNative::lod_cells);
	ClassDB::bind_method(D_METHOD("chart_pixels", "n", "pal", "px"), &WireDecodeNative::chart_pixels);
	ClassDB::bind_method(D_METHOD("tiles_from_runs", "rle", "chunk_size"), &WireDecodeNative::tiles_from_runs, DEFVAL(32));
	ClassDB::bind_method(D_METHOD("chart_rgb", "n", "pal", "px"), &WireDecodeNative::chart_rgb);
}
