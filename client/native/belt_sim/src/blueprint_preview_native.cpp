// SPDX-License-Identifier: GPL-3.0-or-later
#include "blueprint_preview_native.h"

#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <queue>
#include <utility>

namespace godot {

namespace {

constexpr int32_t kBpStepsX[4] = {0, 2, 0, -2};
constexpr int32_t kBpStepsY[4] = {-2, 0, 2, 0};
constexpr float kOutlineRadius = 16.0f;
constexpr int32_t kMaxOutlines = 64;
constexpr float kBlockRadius = 24.0f;
constexpr int32_t kMaxAnchors = 32;
constexpr int32_t kMaxQueryUnits = 128;
constexpr int64_t kQueryCooldownMsec = 300;
constexpr float kRailLineWidth = 0.42f;

static inline int64_t pack_i32(int32_t p_x, int32_t p_y) {
	return (static_cast<int64_t>(p_x) << 32) | static_cast<uint32_t>(p_y);
}

static inline int64_t pack_i32_3(int32_t p_x, int32_t p_y, int32_t p_z) {
	return (static_cast<int64_t>(p_x & 0xFFFFF) << 40)
			| (static_cast<int64_t>(p_y & 0xFFFFF) << 20)
			| static_cast<int64_t>(p_z & 0xFFFFF);
}

static inline int32_t floor_div32(int32_t p_v) {
	return (p_v >= 0) ? (p_v >> 5) : -(((-p_v) + 31) >> 5);
}

static inline int32_t posmod_i(int32_t p_a, int32_t p_m) {
	const int32_t r = p_a % p_m;
	return (r < 0) ? (r + p_m) : r;
}

static inline int32_t sign_i(int32_t p_v) {
	return (p_v > 0) ? 1 : ((p_v < 0) ? -1 : 0);
}

static inline int32_t round_i(double p_v) {
	return static_cast<int32_t>(std::round(p_v));
}

static inline int32_t floor_i(double p_v) {
	return static_cast<int32_t>(std::floor(p_v));
}

static inline int32_t ceil_i(double p_v) {
	return static_cast<int32_t>(std::ceil(p_v));
}

static inline int32_t mirrored_dir(const String &p_type, int32_t p_dir) {
	if (p_type == "straight-rail" || p_type == "elevated-straight-rail") {
		return posmod_i(16 - p_dir, 8);
	}
	if (p_type == "half-diagonal-rail" || p_type == "elevated-half-diagonal-rail") {
		return posmod_i(18 - p_dir, 8);
	}
	if (p_type == "curved-rail-a" || p_type == "elevated-curved-rail-a"
			|| p_type == "curved-rail-b" || p_type == "elevated-curved-rail-b") {
		return posmod_i(18 - p_dir, 16);
	}
	// A tank's connections are on two opposite corners: mirrored, they are on the other two.
	if (p_type == "storage-tank") {
		return posmod_i(p_dir + 4, 8);
	}
	return posmod_i(16 - p_dir, 16);
}

static Rect2 box_rect(const Vector2 &p_min, const Vector2 &p_max, const Vector2 &p_pos, int32_t p_dir) {
	Vector2 a = p_min;
	Vector2 b = p_max;
	switch (posmod_i(round_i(static_cast<double>(p_dir) / 4.0), 4)) {
		case 1:
			a = Vector2(-p_max.y, p_min.x);
			b = Vector2(-p_min.y, p_max.x);
			break;
		case 2:
			a = -p_max;
			b = -p_min;
			break;
		case 3:
			a = Vector2(p_min.y, -p_max.x);
			b = Vector2(p_max.y, -p_min.x);
			break;
		default:
			break;
	}
	return Rect2(p_pos + a, b - a);
}

static bool belt_feeds(int32_t p_dir, const String &p_type, int32_t p_other_dir, const String &p_end) {
	if (p_other_dir != p_dir) {
		return false;
	}
	if (p_type == "underground-belt" || p_type == "linked-belt") {
		return p_end == "o";
	}
	return true;
}

static bool belt_continues(int32_t p_dir, const String &p_type, int32_t p_other_dir,
		const String &p_end, const String &p_shape) {
	if (p_other_dir == p_dir) {
		if (p_type == "underground-belt" || p_type == "linked-belt") {
			return p_end != "o";
		}
		return true;
	}
	if (p_type != "transport-belt") {
		return false;
	}
	if (p_shape == "l") {
		return p_other_dir == (p_dir + 12) % 16;
	}
	if (p_shape == "r") {
		return p_other_dir == (p_dir + 4) % 16;
	}
	return false;
}

static inline void write_xform_row(float *p_dst, const Transform3D &p_t) {
	p_dst[0] = p_t.basis.rows[0].x;
	p_dst[1] = p_t.basis.rows[0].y;
	p_dst[2] = p_t.basis.rows[0].z;
	p_dst[3] = p_t.origin.x;
	p_dst[4] = p_t.basis.rows[1].x;
	p_dst[5] = p_t.basis.rows[1].y;
	p_dst[6] = p_t.basis.rows[1].z;
	p_dst[7] = p_t.origin.y;
	p_dst[8] = p_t.basis.rows[2].x;
	p_dst[9] = p_t.basis.rows[2].y;
	p_dst[10] = p_t.basis.rows[2].z;
	p_dst[11] = p_t.origin.z;
	p_dst[12] = 0.0f;
	p_dst[13] = 0.0f;
	p_dst[14] = 0.0f;
	p_dst[15] = 0.0f;
}

static String rail_base_name(const String &p_type) {
	if (p_type.begins_with("elevated-")) {
		return p_type.substr(9);
	}
	return p_type;
}

static bool is_straight_rail_type(const String &p_type) {
	return p_type == "straight-rail" || p_type == "elevated-straight-rail" || p_type == "legacy-straight-rail";
}

static bool is_curved_rail_base(const String &p_base) {
	return p_base == "curved-rail-a" || p_base == "curved-rail-b" || p_base == "legacy-curved-rail";
}

static Dictionary make_line_mark(const Vector2 &p_a, const Vector2 &p_b, const Color &p_col,
		float p_w, float p_y0, float p_y1) {
	Dictionary m;
	m["k"] = "line";
	m["a"] = p_a;
	m["b"] = p_b;
	m["c"] = p_col;
	m["w"] = p_w;
	if (p_y0 != 0.0f) {
		m["y"] = p_y0;
	}
	if (!Math::is_nan(p_y1) && p_y1 != p_y0) {
		m["y2"] = p_y1;
	}
	return m;
}

static Dictionary make_area_mark(const Rect2 &p_rect, const Color &p_fill, const Color &p_edge, float p_y, bool p_over) {
	Dictionary m;
	m["k"] = "area";
	m["rect"] = p_rect;
	m["fill"] = p_fill;
	m["edge"] = p_edge;
	if (p_y != 0.0f) {
		m["y"] = p_y;
	}
	if (p_over) {
		m["over"] = true;
	}
	return m;
}

static inline uint32_t classify_proto_flags(const String &p_type) {
	uint32_t f = 0;
	if (p_type == "transport-belt") {
		f |= (1u << 0) | (1u << 1) | (1u << 2) | (1u << 3);
	} else if (p_type == "underground-belt" || p_type == "linked-belt") {
		f |= (1u << 0) | (1u << 1) | (1u << 2) | (1u << 4);
	} else if (p_type == "splitter" || p_type == "lane-splitter") {
		f |= (1u << 1) | (1u << 2);
	} else if (p_type == "loader" || p_type == "loader-1x1") {
		f |= (1u << 1);
	} else if (p_type == "pipe" || p_type == "infinity-pipe") {
		f |= (1u << 5);
	} else if (p_type == "heat-pipe") {
		f |= (1u << 5) | (1u << 6);
	} else if (p_type == "pipe-to-ground") {
		f |= (1u << 5) | (1u << 7);
	} else if (p_type == "wall") {
		f |= (1u << 8);
	} else if (p_type == "gate") {
		f |= (1u << 9);
	} else if (p_type == "assembling-machine" || p_type == "furnace") {
		f |= (1u << 10);
	} else if (p_type == "ammo-turret" || p_type == "electric-turret"
			|| p_type == "fluid-turret" || p_type == "artillery-turret") {
		f |= (1u << 11);
	} else if (p_type == "resource" || p_type == "entity-ghost" || p_type == "tile-ghost") {
		f |= (1u << 12);
	} else if (p_type == "tree" || p_type == "simple-entity" || p_type == "plant") {
		f |= (1u << 13);
	} else if (p_type == "cliff") {
		f |= (1u << 14);
	}
	return f;
}

} // namespace

// --- Blueprint Preview ---

void BlueprintPreviewNative::_sync_protos(Object *p_protos) {
	if (p_protos == nullptr) {
		return;
	}
	const int64_t ver = static_cast<int64_t>(p_protos->get("version"));
	if (ver == _protos_ver && !_protos.empty()) {
		return;
	}
	_protos_ver = ver;
	_protos.clear();
	_xprops_cache.clear();
	const Variant ents_var = p_protos->get("entities");
	if (ents_var.get_type() != Variant::DICTIONARY) {
		return;
	}
	const Dictionary ents = ents_var;
	const Array vals = ents.values();
	_protos.reserve(static_cast<size_t>(vals.size()));
	for (int64_t i = 0; i < vals.size(); ++i) {
		Object *ep = Object::cast_to<Object>(vals[i]);
		if (ep == nullptr) {
			continue;
		}
		BpProtoInfo info;
		info.id = static_cast<int32_t>(ep->get("id"));
		info.name = ep->get("name");
		info.type = ep->get("type");
		info.tile_size = ep->get("tile_size");
		info.box_min = ep->get("box_min");
		info.box_max = ep->get("box_max");
		info.flags = classify_proto_flags(info.type);
		info.proto_obj = vals[i];
		_protos[info.id] = std::move(info);
	}
}

void BlueprintPreviewNative::bp_begin(const Array &p_entries, const Array &p_tiles, int32_t p_turn,
		bool p_mirror, Object *p_protos) {
	_entries = p_entries;
	_tiles = p_tiles;
	_turn = posmod_i(p_turn, 4);
	_mirror = p_mirror;
	_place.clear();
	_place.reserve(static_cast<size_t>(p_entries.size()));
	_belt_at.clear();
	_belt_tile_at.clear();
	_pipe_at.clear();
	_wall_at.clear();
	_models_seen.clear();
	_turret_spots = Array();
	_sync_protos(p_protos);
}

Dictionary BlueprintPreviewNative::bp_step_place(int32_t p_from, int32_t p_count) {
	const int32_t total = static_cast<int32_t>(_entries.size());
	const int32_t end = std::min(p_from + p_count, total);
	for (int32_t idx = p_from; idx < end; ++idx) {
		const Variant &ev = _entries[idx];
		if (ev.get_type() != Variant::DICTIONARY) {
			_place.emplace_back();
			continue;
		}
		const Dictionary e = ev;
		const int32_t pid = static_cast<int32_t>(e.get("p", -1));
		auto pit = _protos.find(pid);
		if (pit == _protos.end()) {
			_place.emplace_back();
			continue;
		}
		const BpProtoInfo &info = pit->second;
		Vector2 at = e.get("at", Vector2());
		int32_t dir = static_cast<int32_t>(e.get("d", 0));
		bool flipped = static_cast<bool>(e.get("f", false));
		if (_mirror) {
			at.x = -at.x;
			dir = mirrored_dir(info.type, dir);
			if ((info.flags & BPF_MIRROR) != 0) {
				flipped = !flipped;
			}
		}
		for (int32_t t = 0; t < _turn; ++t) {
			at = Vector2(-at.y, at.x);
		}
		dir = posmod_i(dir + _turn * 4, 16);
		const Variant x_var = e.get("x", Variant());
		Dictionary raw_x = (x_var.get_type() == Variant::DICTIONARY) ? Dictionary(x_var) : Dictionary();

		BpPlaceEntry pe;
		pe.valid = true;
		pe.proto_id = pid;
		pe.at = at;
		pe.dir = dir;
		pe.flipped = flipped;
		pe.raw_x = raw_x;
		Vector2i sz = info.tile_size;
		if (posmod_i(round_i(static_cast<double>(dir) / 4.0), 2) == 1) {
			sz = Vector2i(sz.y, sz.x);
		}
		pe.size = sz;
		if (info.tile_size == Vector2i(2, 1)) {
			pe.gpos = ((dir >> 2) % 2 == 0) ? Vector2(0.0f, 0.5f) : Vector2(0.5f, 0.0f);
		} else {
			pe.gpos = Vector2(0.5f, 0.5f);
		}
		_place.push_back(std::move(pe));

		if ((info.flags & BPF_TURRET) != 0) {
			Array ts;
			ts.resize(3);
			ts[0] = info.id;
			ts[1] = at;
			ts[2] = dir;
			_turret_spots.append(ts);
		}
		const int32_t kx = round_i(static_cast<double>(at.x) * 2.0);
		const int32_t ky = round_i(static_cast<double>(at.y) * 2.0);
		const int64_t k = pack_i32(kx, ky);
		if ((info.flags & BPF_BELT) != 0) {
			_belt_at[k] = idx;
		} else if ((info.flags & BPF_PIPE) != 0) {
			_pipe_at[k] = idx;
		} else if ((info.flags & (BPF_WALL | BPF_GATE)) != 0) {
			_wall_at[k] = idx;
		}
		if ((info.flags & BPF_BELT_LIKE) != 0) {
			if (info.tile_size == Vector2i(2, 1)) {
				const int32_t sx = ((dir >> 2) % 2 == 0) ? 1 : 0;
				const int32_t sy = 1 - sx;
				_belt_tile_at[pack_i32(kx - sx, ky - sy)] = idx;
				_belt_tile_at[pack_i32(kx + sx, ky + sy)] = idx;
			} else {
				_belt_tile_at[k] = idx;
			}
		}
	}
	Dictionary out;
	out["next"] = end;
	out["done"] = (end >= total);
	if (end >= total) {
		out["turret_spots"] = _turret_spots;
	}
	return out;
}

bool BlueprintPreviewNative::_belt_feeds_at(int32_t p_kx, int32_t p_ky, int32_t p_dir) const {
	auto it = _belt_at.find(pack_i32(p_kx, p_ky));
	if (it == _belt_at.end()) {
		return false;
	}
	const int32_t j = it->second;
	if (j < 0 || static_cast<size_t>(j) >= _place.size() || !_place[static_cast<size_t>(j)].valid) {
		return false;
	}
	const BpPlaceEntry &pe = _place[static_cast<size_t>(j)];
	auto pit = _protos.find(pe.proto_id);
	if (pit == _protos.end()) {
		return false;
	}
	const String u = pe.raw_x.has("u") ? String(pe.raw_x["u"]) : String();
	return belt_feeds(p_dir, pit->second.type, pe.dir, u);
}

String BlueprintPreviewNative::_belt_shape(int32_t p_kx, int32_t p_ky, int32_t p_dir) const {
	const int32_t ci = (p_dir >> 2) & 3;
	if (_belt_feeds_at(p_kx - kBpStepsX[ci], p_ky - kBpStepsY[ci], p_dir)) {
		return "s";
	}
	const int32_t li = (ci + 3) % 4;
	const int32_t ri = (ci + 1) % 4;
	const bool left = _belt_feeds_at(p_kx + kBpStepsX[li], p_ky + kBpStepsY[li], ri * 4);
	const bool right = _belt_feeds_at(p_kx + kBpStepsX[ri], p_ky + kBpStepsY[ri], li * 4);
	if (left != right) {
		return left ? "l" : "r";
	}
	return "s";
}

int32_t BlueprintPreviewNative::_pipe_mask(int32_t p_kx, int32_t p_ky, bool p_heat) const {
	int32_t mask = 0;
	for (int32_t i = 0; i < 4; ++i) {
		auto it = _pipe_at.find(pack_i32(p_kx + kBpStepsX[i], p_ky + kBpStepsY[i]));
		if (it == _pipe_at.end()) {
			continue;
		}
		const BpPlaceEntry &pe = _place[static_cast<size_t>(it->second)];
		if (!pe.valid) {
			continue;
		}
		auto pit = _protos.find(pe.proto_id);
		if (pit == _protos.end()) {
			continue;
		}
		const String &ptype = pit->second.type;
		if (p_heat != (ptype == "heat-pipe")) {
			continue;
		}
		if (ptype == "pipe-to-ground" && pe.dir != ((i + 2) % 4) * 4) {
			continue;
		}
		mask |= (1 << i);
	}
	return mask;
}

int32_t BlueprintPreviewNative::_wall_mask(int32_t p_kx, int32_t p_ky) const {
	int32_t mask = 0;
	for (int32_t i = 0; i < 4; ++i) {
		auto it = _wall_at.find(pack_i32(p_kx + kBpStepsX[i], p_ky + kBpStepsY[i]));
		if (it == _wall_at.end()) {
			continue;
		}
		const BpPlaceEntry &pe = _place[static_cast<size_t>(it->second)];
		if (!pe.valid) {
			continue;
		}
		auto pit = _protos.find(pe.proto_id);
		if (pit == _protos.end()) {
			continue;
		}
		if (pit->second.type == "gate" && (pe.dir / 4) % 2 != (i % 2)) {
			continue;
		}
		mask |= (1 << i);
	}
	if ((mask & 6) == 6) {
		auto it = _wall_at.find(pack_i32(p_kx + 2, p_ky + 2));
		if (it != _wall_at.end()) {
			const BpPlaceEntry &pe = _place[static_cast<size_t>(it->second)];
			if (pe.valid) {
				auto pit = _protos.find(pe.proto_id);
				if (pit != _protos.end() && pit->second.type == "wall") {
					mask |= 16;
				}
			}
		}
	}
	return mask;
}

int32_t BlueprintPreviewNative::_compute_belt_ends(const BpProtoInfo &p_info, const BpPlaceEntry &p_pe) const {
	if ((p_info.flags & BPF_CAPPED_BELT) == 0) {
		return 0;
	}
	const int32_t ci = (p_pe.dir >> 2) & 3;
	const int32_t sx = kBpStepsX[ci];
	const int32_t sy = kBpStepsY[ci];
	String under;
	if ((p_info.flags & BPF_UNDERGROUND_BELT) != 0) {
		under = p_pe.extra.has("u") ? String(p_pe.extra["u"]) : String("i");
	}
	const String own_shape = p_pe.extra.has("s") ? String(p_pe.extra["s"]) : String("s");
	const bool starts = (under != "o") && (own_shape == "s");
	const bool ends = (under != "i");
	int32_t mask = 0;

	const int32_t kx = round_i(static_cast<double>(p_pe.at.x) * 2.0);
	const int32_t ky = round_i(static_cast<double>(p_pe.at.y) * 2.0);
	Vector2i tiles[2];
	int32_t n_tiles = 1;
	if (p_info.tile_size == Vector2i(2, 1)) {
		const int32_t tx = (ci % 2 == 0) ? 1 : 0;
		const int32_t ty = 1 - tx;
		tiles[0] = Vector2i(kx - tx, ky - ty);
		tiles[1] = Vector2i(kx + tx, ky + ty);
		n_tiles = 2;
	} else {
		tiles[0] = Vector2i(kx, ky);
	}

	for (int32_t i = 0; i < n_tiles; ++i) {
		const Vector2i tk = tiles[i];
		if (starts) {
			bool fed = false;
			auto bit = _belt_tile_at.find(pack_i32(tk.x - sx, tk.y - sy));
			if (bit != _belt_tile_at.end()) {
				const BpPlaceEntry &bp = _place[static_cast<size_t>(bit->second)];
				if (bp.valid) {
					auto bpit = _protos.find(bp.proto_id);
					if (bpit != _protos.end()) {
						const String bu = bp.raw_x.has("u") ? String(bp.raw_x["u"]) : String();
						fed = belt_feeds(p_pe.dir, bpit->second.type, bp.dir, bu);
					}
				}
			}
			if (!fed) {
				mask |= (1 << (2 * i));
			}
		}
		if (ends) {
			bool taken = false;
			auto fit = _belt_tile_at.find(pack_i32(tk.x + sx, tk.y + sy));
			if (fit != _belt_tile_at.end()) {
				const int32_t fj = fit->second;
				const BpPlaceEntry &fp = _place[static_cast<size_t>(fj)];
				if (fp.valid) {
					auto fpit = _protos.find(fp.proto_id);
					if (fpit != _protos.end()) {
						const String &ftype = fpit->second.type;
						String fshape = "s";
						if (fp.extra.has("s")) {
							fshape = String(fp.extra["s"]);
						} else if (ftype == "transport-belt") {
							const int32_t fkx = round_i(static_cast<double>(fp.at.x) * 2.0);
							const int32_t fky = round_i(static_cast<double>(fp.at.y) * 2.0);
							fshape = _belt_shape(fkx, fky, fp.dir);
						}
						const String fu = fp.raw_x.has("u") ? String(fp.raw_x["u"]) : String();
						taken = belt_continues(p_pe.dir, ftype, fp.dir, fu, fshape);
					}
				}
			}
			if (!taken) {
				mask |= (2 << (2 * i));
			}
		}
	}
	return mask;
}

Dictionary BlueprintPreviewNative::bp_step_extra(int32_t p_from, int32_t p_count, const Dictionary &p_fluid_ports) {
	const int32_t total = static_cast<int32_t>(_place.size());
	const int32_t end = std::min(p_from + p_count, total);
	Array new_models;
	for (int32_t idx = p_from; idx < end; ++idx) {
		BpPlaceEntry &pe = _place[static_cast<size_t>(idx)];
		if (!pe.valid) {
			continue;
		}
		auto pit = _protos.find(pe.proto_id);
		if (pit == _protos.end()) {
			continue;
		}
		const BpProtoInfo &info = pit->second;
		const int32_t kx = round_i(static_cast<double>(pe.at.x) * 2.0);
		const int32_t ky = round_i(static_cast<double>(pe.at.y) * 2.0);
		Dictionary extra;
		uint64_t xtag = 0;
		if ((info.flags & BPF_TRANSPORT_BELT) != 0) {
			const String s = _belt_shape(kx, ky, pe.dir);
			extra["s"] = s;
			xtag = (s == "l") ? 1u : ((s == "r") ? 2u : 0u);
		} else if ((info.flags & BPF_UNDERGROUND_BELT) != 0) {
			const String u = (pe.raw_x.has("u") && String(pe.raw_x["u"]) == "o") ? String("o") : String("i");
			extra["u"] = u;
			xtag = (u == "o") ? 1u : 0u;
		} else if ((info.flags & BPF_PIPE) != 0) {
			const int32_t pc = _pipe_mask(kx, ky, (info.flags & BPF_HEAT_PIPE) != 0);
			extra["pc"] = pc;
			xtag = static_cast<uint64_t>(pc);
		} else if ((info.flags & BPF_WALL) != 0) {
			const int32_t wc = _wall_mask(kx, ky);
			extra["wc"] = wc;
			xtag = static_cast<uint64_t>(wc);
		}
		pe.extra = extra;
		pe.belt_ends = _compute_belt_ends(info, pe);

		uint64_t mkey = static_cast<uint64_t>(static_cast<uint32_t>(info.id));
		mkey = (mkey << 8) | static_cast<uint64_t>(pe.dir & 0xFF);
		mkey = (mkey << 12) | (static_cast<uint64_t>(pe.belt_ends) & 0xFFF);
		mkey = (mkey << 12) | (xtag & 0xFFF);
		if (_models_seen.insert(mkey).second) {
			Array mspec;
			mspec.resize(7);
			mspec[0] = info.name;
			mspec[1] = info.type;
			mspec[2] = extra;
			mspec[3] = pe.dir;
			mspec[4] = pe.gpos;
			mspec[5] = pe.belt_ends;
			mspec[6] = p_fluid_ports.get(info.id, Variant());
			new_models.append(mspec);
		}
	}
	Dictionary out;
	out["next"] = end;
	out["done"] = (end >= total);
	out["models"] = new_models;
	return out;
}

Array BlueprintPreviewNative::bp_get_build_slice(int32_t p_from, int32_t p_count) const {
	const int32_t total = static_cast<int32_t>(_place.size());
	const int32_t end = std::min(p_from + p_count, total);
	Array out;
	if (end <= p_from) {
		return out;
	}
	out.resize(end - p_from);
	for (int32_t idx = p_from; idx < end; ++idx) {
		const BpPlaceEntry &pe = _place[static_cast<size_t>(idx)];
		if (!pe.valid) {
			continue;
		}
		auto pit = _protos.find(pe.proto_id);
		if (pit == _protos.end()) {
			continue;
		}
		Array row;
		row.resize(8);
		row[0] = pit->second.proto_obj;
		row[1] = pe.at;
		row[2] = pe.dir;
		row[3] = pe.flipped;
		row[4] = pe.extra;
		row[5] = pe.belt_ends;
		row[6] = pe.size;
		row[7] = pe.gpos;
		out[idx - p_from] = row;
	}
	return out;
}

Array BlueprintPreviewNative::bp_get_alt_entries() const {
	Array out;
	out.resize(static_cast<int64_t>(_place.size()));
	for (size_t i = 0; i < _place.size(); ++i) {
		const BpPlaceEntry &pe = _place[i];
		if (!pe.valid) {
			continue;
		}
		auto pit = _protos.find(pe.proto_id);
		if (pit == _protos.end()) {
			continue;
		}
		Array row;
		row.resize(5);
		row[0] = pit->second.proto_obj;
		row[1] = pe.at;
		row[2] = pe.dir;
		row[3] = pe.flipped;
		row[4] = pe.raw_x;
		out[static_cast<int64_t>(i)] = row;
	}
	return out;
}

PackedFloat32Array BlueprintPreviewNative::bp_pack_transforms(const Array &p_xforms, int32_t p_from, int32_t p_count) const {
	const int32_t total = static_cast<int32_t>(p_xforms.size());
	const int32_t start = std::clamp(p_from, 0, total);
	const int32_t count = (p_count < 0) ? (total - start) : std::clamp(p_count, 0, total - start);
	PackedFloat32Array buf;
	if (count <= 0) {
		return buf;
	}
	buf.resize(static_cast<int64_t>(count) * 16);
	float *w = buf.ptrw();
	for (int32_t i = 0; i < count; ++i) {
		const Transform3D t = p_xforms[start + i];
		write_xform_row(w + static_cast<size_t>(i) * 16u, t);
	}
	return buf;
}

PackedFloat32Array BlueprintPreviewNative::bp_tile_transforms_packed(const Array &p_tiles, int32_t p_turn, bool p_mirror) const {
	const int32_t n = static_cast<int32_t>(p_tiles.size());
	PackedFloat32Array buf;
	if (n <= 0) {
		return buf;
	}
	const int32_t turns = posmod_i(p_turn, 4);
	buf.resize(static_cast<int64_t>(n) * 16);
	float *w = buf.ptrw();
	const Basis b = Basis::from_scale(Vector3(0.96f, 0.02f, 0.96f));
	for (int32_t i = 0; i < n; ++i) {
		Vector2 c = Vector2(p_tiles[i]) + Vector2(0.5f, 0.5f);
		if (p_mirror) {
			c.x = -c.x;
		}
		for (int32_t q = 0; q < turns; ++q) {
			c = Vector2(-c.y, c.x);
		}
		write_xform_row(w + static_cast<size_t>(i) * 16u, Transform3D(b, Vector3(c.x, 0.04f, c.y)));
	}
	return buf;
}

const BlueprintPreviewNative::BpXpropsInfo &BlueprintPreviewNative::_get_xprops(
		int32_t p_pid, const Variant &p_proto_obj, const Callable &p_xprops) {
	auto it = _xprops_cache.find(p_pid);
	if (it != _xprops_cache.end()) {
		return it->second;
	}
	BpXpropsInfo info;
	info.loaded = true;
	if (p_xprops.is_valid() && p_proto_obj.get_type() != Variant::NIL) {
		const Variant xv = p_xprops.call(p_proto_obj);
		if (xv.get_type() == Variant::DICTIONARY) {
			const Dictionary x = xv;
			info.fg = String(x.get("fg", ""));
			info.on_water = x.has("wb") && !x.has("tb");
			const Variant cbv = x.get("cb", Variant());
			if (cbv.get_type() == Variant::ARRAY) {
				const Array cb = cbv;
				if (cb.size() == 4) {
					info.has_cb = true;
					info.cb_min = Vector2(static_cast<float>(cb[0]), static_cast<float>(cb[1]));
					info.cb_max = Vector2(static_cast<float>(cb[2]), static_cast<float>(cb[3]));
				}
			}
		}
	}
	auto res = _xprops_cache.emplace(p_pid, std::move(info));
	return res.first->second;
}

void BlueprintPreviewNative::bp_set_check_items(const Array &p_items, Object *p_protos,
		const Dictionary &p_replace_groups, const Callable &p_xprops) {
	_sync_protos(p_protos);
	_replace_groups = p_replace_groups;
	_xprops_cache.clear();
	const int32_t n = static_cast<int32_t>(p_items.size());
	_check_items.clear();
	_check_items.reserve(static_cast<size_t>(n));
	_bad.assign(static_cast<size_t>(n), 0);

	for (int32_t i = 0; i < n; ++i) {
		BpCheckItem ci;
		const Variant &iv = p_items[i];
		if (iv.get_type() == Variant::ARRAY) {
			const Array it = iv;
			if (it.size() >= 3) {
				Object *pobj = Object::cast_to<Object>(it[0]);
				if (pobj != nullptr) {
					ci.proto_id = static_cast<int32_t>(pobj->get("id"));
					ci.type = String(pobj->get("type"));
					ci.group = String(p_replace_groups.get(ci.type, ""));
					const BpXpropsInfo &xp = _get_xprops(ci.proto_id, it[0], p_xprops);
					ci.fg = xp.fg;
					ci.on_water = xp.on_water;
				}
				ci.local_at = it[1];
				ci.size = it[2];
			}
		}
		_check_items.push_back(std::move(ci));
	}
}

const BlueprintPreviewNative::BpChunkIndex *BlueprintPreviewNative::_index_for(
		Object *p_world, const Dictionary &p_chunks, Object *p_protos_obj,
		int32_t p_cx, int32_t p_cy, const Callable &p_xprops) {
	if (p_cx == _last_idx_cx && p_cy == _last_idx_cy) {
		return _last_idx_ptr;
	}
	const int64_t ckey = pack_i32(p_cx, p_cy);
	const Variant cv_var = p_chunks.get(Vector2i(p_cx, p_cy), Variant());
	Object *cv_obj = Object::cast_to<Object>(cv_var);
	const BpChunkIndex *got = nullptr;
	if (cv_obj != nullptr) {
		const int64_t inst_id = static_cast<int64_t>(cv_obj->get_instance_id());
		auto it = _index.find(ckey);
		if (it != _index.end() && it->second.inst_id == inst_id) {
			got = &it->second;
		} else {
			if (_index.size() > static_cast<size_t>(MAX_INDEXED)) {
				_index.clear();
				_unloaded.clear();
			}
			BpChunkIndex &idx = _index[ckey];
			idx.inst_id = inst_id;
			idx.solid.fill(0);
			idx.nature.fill(0);
			idx.water.fill(0);

			const Variant tile_var = cv_obj->get("tile_ids");
			if (tile_var.get_type() == Variant::PACKED_INT32_ARRAY && p_protos_obj != nullptr) {
				const PackedInt32Array tids = tile_var;
				if (tids.size() == CHUNK * CHUNK) {
					const PackedByteArray tile_water = p_protos_obj->get("tile_is_water");
					const int32_t *tptr = tids.ptr();
					const uint8_t *wptr = tile_water.ptr();
					const int64_t wlen = tile_water.size();
					for (int32_t k = 0; k < CHUNK * CHUNK; ++k) {
						const int32_t tid = tptr[k];
						if (tid >= 0 && tid < wlen) {
							const uint8_t flag = wptr[tid];
							if (flag == 2) {
								idx.solid[static_cast<size_t>(k)] = VOID_TILE;
							} else if (flag == 1) {
								idx.water[static_cast<size_t>(k)] = 1;
							}
						}
					}
				}
			}

			const Rect2 area(static_cast<float>(p_cx * CHUNK), static_cast<float>(p_cy * CHUNK),
					static_cast<float>(CHUNK), static_cast<float>(CHUNK));
			const Rect2 near = area.grow(REACH);
			for (int32_t dy = -1; dy <= 1; ++dy) {
				for (int32_t dx = -1; dx <= 1; ++dx) {
					const Variant ocv_var = p_chunks.get(Vector2i(p_cx + dx, p_cy + dy), Variant());
					Object *ocv_obj = Object::cast_to<Object>(ocv_var);
					if (ocv_obj == nullptr) {
						continue;
					}
					const Variant ents_var = ocv_obj->get("entities");
					if (ents_var.get_type() != Variant::DICTIONARY) {
						continue;
					}
					const Dictionary ents = ents_var;
					const Array vals = ents.values();
					for (int64_t vi = 0; vi < vals.size(); ++vi) {
						Object *rec = Object::cast_to<Object>(vals[vi]);
						if (rec == nullptr) {
							continue;
						}
						const Vector2 rpos = rec->get("pos");
						if ((dx != 0 || dy != 0) && !near.has_point(rpos)) {
							continue;
						}
						const Variant ex_var = rec->get("extra");
						if (ex_var.get_type() == Variant::DICTIONARY && Dictionary(ex_var).has("hid")) {
							continue;
						}
						const int32_t rpid = static_cast<int32_t>(rec->get("proto_id"));
						auto pit = _protos.find(rpid);
						if (pit == _protos.end() || (pit->second.flags & BPF_PASSABLE) != 0) {
							continue;
						}
						const int32_t rdir = static_cast<int32_t>(rec->get("dir"));
						const BpXpropsInfo &xp = _get_xprops(rpid, pit->second.proto_obj, p_xprops);
						const Rect2 srect = xp.has_cb
								? box_rect(xp.cb_min, xp.cb_max, rpos, rdir)
								: box_rect(pit->second.box_min, pit->second.box_max, rpos, rdir);
						const Rect2 rect = srect.grow(-0.05f).intersection(area);
						if (rect.size.x <= 0.0f || rect.size.y <= 0.0f) {
							continue;
						}
						const bool is_nature = (pit->second.flags & BPF_NATURE) != 0;
						const bool is_cliff = (pit->second.flags & BPF_CLIFF) != 0;
						const int32_t y0 = floor_i(rect.position.y);
						const int32_t y1 = ceil_i(rect.position.y + rect.size.y);
						const int32_t x0 = floor_i(rect.position.x);
						const int32_t x1 = ceil_i(rect.position.x + rect.size.x);
						for (int32_t ty = y0; ty < y1; ++ty) {
							for (int32_t tx = x0; tx < x1; ++tx) {
								const int32_t k = (ty - p_cy * CHUNK) * CHUNK + (tx - p_cx * CHUNK);
								if (k < 0 || k >= CHUNK * CHUNK) {
									continue;
								}
								if (is_nature) {
									idx.nature[static_cast<size_t>(k)] |= 1;
									continue;
								}
								if (is_cliff) {
									idx.nature[static_cast<size_t>(k)] |= 2;
									continue;
								}
								const int32_t cur = idx.solid[static_cast<size_t>(k)];
								if (cur == 0) {
									idx.solid[static_cast<size_t>(k)] = rpid + 1;
								} else if (cur > 0 && cur != rpid + 1) {
									auto wit = _protos.find(cur - 1);
									if (wit == _protos.end() || wit->second.type != pit->second.type) {
										idx.solid[static_cast<size_t>(k)] = MIXED;
									}
								}
							}
						}
					}
				}
			}
			got = &idx;
		}
	} else {
		_index.erase(ckey);
		_unloaded.insert(ckey);
	}
	_last_idx_cx = p_cx;
	_last_idx_cy = p_cy;
	_last_idx_ptr = got;
	return got;
}

bool BlueprintPreviewNative::_is_item_blocked(int32_t p_idx, Object *p_world, const Dictionary &p_chunks,
		Object *p_protos_obj, Vector2 p_centre, int32_t p_mode, const Dictionary &p_replace_groups,
		const Callable &p_xprops, const Callable &p_refused, bool p_can_decon_cliffs) {
	const BpCheckItem &it = _check_items[static_cast<size_t>(p_idx)];
	if (p_refused.is_valid()) {
		auto rit = _refused_cache.find(it.proto_id);
		bool ref_val = false;
		if (rit != _refused_cache.end()) {
			ref_val = rit->second;
		} else {
			ref_val = static_cast<bool>(p_refused.call(it.proto_id));
			_refused_cache[it.proto_id] = ref_val;
		}
		if (ref_val) {
			return true;
		}
	}
	const Vector2 pos = p_centre + it.local_at;
	const int32_t x0 = floor_i(static_cast<double>(pos.x) - static_cast<double>(it.size.x) * 0.5 + 0.05);
	const int32_t y0 = floor_i(static_cast<double>(pos.y) - static_cast<double>(it.size.y) * 0.5 + 0.05);
	for (int32_t dy = 0; dy < it.size.y; ++dy) {
		for (int32_t dx = 0; dx < it.size.x; ++dx) {
			const int32_t tx = x0 + dx;
			const int32_t ty = y0 + dy;
			const int32_t cx = floor_div32(tx);
			const int32_t cy = floor_div32(ty);
			const BpChunkIndex *ix = _index_for(p_world, p_chunks, p_protos_obj, cx, cy, p_xprops);
			if (ix == nullptr) {
				continue;
			}
			const int32_t k = (ty - cy * CHUNK) * CHUNK + (tx - cx * CHUNK);
			const int32_t id = ix->solid[static_cast<size_t>(k)];
			if (id == VOID_TILE) {
				return true;
			}
			if (it.on_water && ix->water[static_cast<size_t>(k)] != 0) {
				return true;
			}
			if (p_mode < 2) {
				if (id == MIXED) {
					return true;
				}
				if (id > 0) {
					auto oit = _protos.find(id - 1);
					if (oit != _protos.end()) {
						const BpProtoInfo &other = oit->second;
						if (!it.fg.is_empty()) {
							const BpXpropsInfo &oxp = _get_xprops(other.id, other.proto_obj, p_xprops);
							if (oxp.fg != it.fg) {
								return true;
							}
						} else if (other.type != it.type) {
							const String ogroup = String(p_replace_groups.get(other.type, ""));
							if (it.group.is_empty() || ogroup != it.group) {
								return true;
							}
						}
					}
				}
				const uint8_t nat = ix->nature[static_cast<size_t>(k)];
				if (p_mode == 0 && nat != 0) {
					return true;
				}
				if (p_mode == 1 && (nat & 2) != 0 && !p_can_decon_cliffs) {
					return true;
				}
			}
		}
	}
	return false;
}

Dictionary BlueprintPreviewNative::bp_check_step(Object *p_world, Vector2 p_centre, int32_t p_mode,
		int32_t p_check_i, int32_t p_check_left, int64_t p_deadline_usec,
		const Callable &p_xprops, const Callable &p_refused, bool p_can_decon_cliffs) {
	Dictionary out;
	const int32_t n = static_cast<int32_t>(_check_items.size());
	if (p_world == nullptr || n == 0 || p_check_left <= 0) {
		out["check_i"] = p_check_i;
		out["check_left"] = 0;
		out["checked_delta"] = 0;
		out["changes"] = PackedInt32Array();
		return out;
	}
	const Variant protos_var = p_world->get("protos");
	Object *protos_obj = Object::cast_to<Object>(protos_var);
	_sync_protos(protos_obj);
	const Variant chunks_var = p_world->get("chunks");
	const Dictionary chunks = (chunks_var.get_type() == Variant::DICTIONARY) ? Dictionary(chunks_var) : Dictionary();

	std::vector<int32_t> changes;
	int32_t check_i = posmod_i(p_check_i, n);
	int32_t check_left = p_check_left;
	int32_t steps = 0;
	Time *time_sing = Time::get_singleton();

	while (check_left > 0) {
		if ((steps & 15) == 15 && static_cast<int64_t>(time_sing->get_ticks_usec()) > p_deadline_usec) {
			break;
		}
		const int32_t i = check_i;
		check_i = (i + 1) % n;
		check_left -= 1;
		steps += 1;
		const uint8_t b = _is_item_blocked(i, p_world, chunks, protos_obj, p_centre, p_mode,
				_replace_groups, p_xprops, p_refused, p_can_decon_cliffs) ? 1 : 0;
		if (b != _bad[static_cast<size_t>(i)]) {
			_bad[static_cast<size_t>(i)] = b;
			changes.push_back(i);
			changes.push_back(static_cast<int32_t>(b));
		}
	}

	PackedInt32Array ch_arr;
	if (!changes.empty()) {
		ch_arr.resize(static_cast<int64_t>(changes.size()));
		std::memcpy(ch_arr.ptrw(), changes.data(), changes.size() * sizeof(int32_t));
	}
	out["check_i"] = check_i;
	out["check_left"] = check_left;
	out["checked_delta"] = steps;
	out["changes"] = ch_arr;
	return out;
}

bool BlueprintPreviewNative::bp_on_changed(Vector2i p_chunk) {
	bool touched = _unloaded.erase(pack_i32(p_chunk.x, p_chunk.y)) > 0;
	for (int32_t dy = -1; dy <= 1; ++dy) {
		for (int32_t dx = -1; dx <= 1; ++dx) {
			if (_index.erase(pack_i32(p_chunk.x + dx, p_chunk.y + dy)) > 0) {
				touched = true;
			}
		}
	}
	_last_idx_cx = 1 << 30;
	_last_idx_ptr = nullptr;
	return touched;
}

void BlueprintPreviewNative::bp_clear_index() {
	_index.clear();
	_unloaded.clear();
	_xprops_cache.clear();
	_refused_cache.clear();
	_last_idx_cx = 1 << 30;
	_last_idx_ptr = nullptr;
}

void BlueprintPreviewNative::bp_reset_check() {
	_refused_cache.clear();
	_last_idx_cx = 1 << 30;
	_last_idx_ptr = nullptr;
}

// --- Drag Build ---

Vector2i BlueprintPreviewNative::drag_follow_step(Vector2i p_d, Vector2i p_heading) const {
	const Vector2i side(-p_heading.y, p_heading.x);
	const int32_t along = p_d.x * p_heading.x + p_d.y * p_heading.y;
	const int32_t off = p_d.x * side.x + p_d.y * side.y;
	if (along > 0 && (std::abs(off) < 2 || std::abs(off) <= along)) {
		return p_heading;
	}
	if (std::abs(off) >= 2) {
		return side * sign_i(off);
	}
	return Vector2i(0, 0);
}

Vector2i BlueprintPreviewNative::drag_wall_step(Vector2i p_d) const {
	if (std::abs(p_d.x) >= std::abs(p_d.y)) {
		return Vector2i(sign_i(p_d.x), 0);
	}
	return Vector2i(0, sign_i(p_d.y));
}

Vector2 BlueprintPreviewNative::drag_aim(Vector2i p_tile, Vector2i p_size) const {
	float ax = static_cast<float>(p_tile.x) + 0.5f;
	float ay = static_cast<float>(p_tile.y) + 0.5f;
	if ((p_size.x & 1) == 0) {
		ax = static_cast<float>(p_tile.x);
	}
	if ((p_size.y & 1) == 0) {
		ay = static_cast<float>(p_tile.y);
	}
	return Vector2(ax, ay);
}

bool BlueprintPreviewNative::drag_overlaps(Vector2i p_a, Vector2i p_b, Vector2i p_size) const {
	return std::abs(p_a.x - p_b.x) < p_size.x && std::abs(p_a.y - p_b.y) < p_size.y;
}

Vector2i BlueprintPreviewNative::drag_size_for(Vector2i p_tile_size, int32_t p_dir) const {
	if (p_dir == 4 || p_dir == 12) {
		return Vector2i(p_tile_size.y, p_tile_size.x);
	}
	return p_tile_size;
}

Array BlueprintPreviewNative::drag_pole_interp(Vector2i p_from, Vector2i p_to) const {
	const int64_t steps = std::max(std::llabs((int64_t)p_to.x - p_from.x), std::llabs((int64_t)p_to.y - p_from.y));
	Array out;
	if (steps <= 0) {
		return out;
	}
	// At most as many tiles as a wall or pipe drag steps at once, counted from p_from.
	const int32_t count = static_cast<int32_t>(std::min<int64_t>(steps, 256));
	out.resize(count);
	const Vector2 v0(static_cast<float>(p_from.x), static_cast<float>(p_from.y));
	const Vector2 v1(static_cast<float>(p_to.x), static_cast<float>(p_to.y));
	for (int32_t i = 1; i <= count; ++i) {
		const Vector2 t = v0.lerp(v1, static_cast<float>(i) / static_cast<float>(steps));
		out[i - 1] = Vector2i(round_i(t.x), round_i(t.y));
	}
	return out;
}

Dictionary BlueprintPreviewNative::drag_wall_path(Vector2i p_cur, Vector2i p_target, int32_t p_budget, Dictionary p_walled) const {
	Vector2i cur = p_cur;
	int32_t used = 0;
	int32_t guard = 0;
	Array place_tiles;
	while (cur != p_target && used < p_budget && guard < 256) {
		guard += 1;
		cur += drag_wall_step(p_target - cur);
		used += 1;
		if (p_walled.has(cur)) {
			continue;
		}
		p_walled[cur] = true;
		place_tiles.append(cur);
	}
	Dictionary out;
	out["cur"] = cur;
	out["place_tiles"] = place_tiles;
	out["used"] = used;
	out["done"] = (cur == p_target || guard >= 256);
	return out;
}

Array BlueprintPreviewNative::drag_pipe_steps(Vector2i p_cur, Vector2i p_target, int32_t p_budget) const {
	Vector2i cur = p_cur;
	int32_t used = 0;
	int32_t guard = 0;
	Array out;
	while (cur != p_target && used < p_budget && guard < 256) {
		guard += 1;
		const Vector2i step = drag_wall_step(p_target - cur);
		cur += step;
		used += 1;
		Array pair;
		pair.resize(2);
		pair[0] = cur;
		pair[1] = step;
		out.append(pair);
	}
	return out;
}

Dictionary BlueprintPreviewNative::drag_belt_follow_steps(Vector2i p_cur, Vector2i p_target,
		Vector2i p_heading, int32_t p_budget) const {
	Vector2i cur = p_cur;
	Vector2i heading = p_heading;
	int32_t used = 0;
	int32_t guard = 0;
	Array steps;
	bool stalled = false;
	while (cur != p_target && used < p_budget && guard < 64) {
		guard += 1;
		const Vector2i step = drag_follow_step(p_target - cur, heading);
		if (step == Vector2i(0, 0)) {
			stalled = true;
			break;
		}
		heading = step;
		cur += step;
		used += 1;
		steps.append(step);
	}
	Dictionary out;
	out["steps"] = steps;
	out["cur"] = cur;
	out["heading"] = heading;
	out["used"] = used;
	out["done"] = (stalled || cur == p_target || guard >= 64);
	return out;
}

Dictionary BlueprintPreviewNative::drag_line_steps(Vector2i p_cur, Vector2i p_target,
		Vector2i p_axis, int32_t p_budget) const {
	Vector2i cur = p_cur;
	int32_t used = 0;
	Array steps;
	while (cur != p_target && used < p_budget && used < 256) {
		const Vector2i diff = p_target - cur;
		const int32_t dot = diff.x * p_axis.x + diff.y * p_axis.y;
		const Vector2i next = (dot > 0) ? (cur + p_axis) : (cur - p_axis);
		steps.append(next);
		cur = next;
		used += 1;
	}
	Dictionary out;
	out["steps"] = steps;
	out["cur"] = cur;
	out["used"] = used;
	out["done"] = (cur == p_target || used >= 256);
	return out;
}

Dictionary BlueprintPreviewNative::drag_pole_eval(const Array &p_path, Vector2i p_line_last, Vector2i p_size,
		float p_reach, const Callable &p_is_pole, const Callable &p_blocked,
		bool p_exact, Vector2 p_pole_last_pos, float p_pole_last_wire) const {
	Dictionary out;
	if (p_path.is_empty()) {
		out["action"] = "none";
		return out;
	}
	const Vector2i newest = p_path[p_path.size() - 1];
	if (p_exact) {
		const Vector2 newest_pos = drag_aim(newest, p_size);
		if (p_is_pole.is_valid()) {
			const Variant existing_v = p_is_pole.call(newest_pos);
			Object *existing = Object::cast_to<Object>(existing_v);
			if (existing != nullptr) {
				const Vector2 epos = existing->get("pos");
				if (epos.distance_squared_to(p_pole_last_pos) > 0.01f) {
					out["action"] = "relink";
					out["existing"] = existing_v;
					out["line_last"] = newest;
					return out;
				}
				out["action"] = "none";
				return out;
			}
		}
		const float max_reach = std::min(p_reach, p_pole_last_wire) + 1e-4f;
		if (newest_pos.distance_to(p_pole_last_pos) <= max_reach) {
			out["action"] = "none";
			return out;
		}
		int32_t placed = -1;
		for (int32_t k = static_cast<int32_t>(p_path.size()) - 1; k >= 0; --k) {
			const Vector2i p = p_path[k];
			if (drag_aim(p, p_size).distance_to(p_pole_last_pos) > max_reach) {
				continue;
			}
			if (p_blocked.is_valid() && !static_cast<bool>(p_blocked.call(p, p_size))) {
				continue;
			}
			placed = k;
			break;
		}
		if (placed < 0) {
			out["action"] = "none";
			return out;
		}
		out["action"] = "place";
		out["at"] = p_path[placed];
		out["slice_from"] = placed + 1;
		return out;
	}
	if (p_is_pole.is_valid() && static_cast<bool>(p_is_pole.call(drag_aim(newest, p_size)))) {
		out["action"] = "reset";
		out["line_last"] = newest;
		return out;
	}
	const Vector2 delta(static_cast<float>(newest.x - p_line_last.x), static_cast<float>(newest.y - p_line_last.y));
	if (delta.length() <= p_reach) {
		out["action"] = "none";
		return out;
	}
	int32_t placed = -1;
	for (int32_t k = static_cast<int32_t>(p_path.size()) - 1; k >= 0; --k) {
		const Vector2i p = p_path[k];
		const Vector2 pd(static_cast<float>(p.x - p_line_last.x), static_cast<float>(p.y - p_line_last.y));
		if (pd.length() > p_reach) {
			continue;
		}
		if (drag_overlaps(p, p_line_last, p_size)) {
			continue;
		}
		if (p_blocked.is_valid() && static_cast<bool>(p_blocked.call(drag_aim(p, p_size), p_size))) {
			continue;
		}
		placed = k;
		break;
	}
	if (placed < 0) {
		out["action"] = "reset";
		out["line_last"] = newest;
		return out;
	}
	out["action"] = "place";
	out["at"] = p_path[placed];
	out["slice_from"] = placed + 1;
	return out;
}

// --- Rail Blocks ---

void BlueprintPreviewNative::rail_set_data(const Dictionary &p_data) {
	_rail_ends.clear();
	_rail_ramp_ends.clear();
	for (auto &v : _rail_signals) {
		v.clear();
	}

	const Variant ends_var = p_data.get("ends", Variant());
	if (ends_var.get_type() == Variant::DICTIONARY) {
		const Dictionary ends = ends_var;
		const Array keys = ends.keys();
		for (int64_t i = 0; i < keys.size(); ++i) {
			const String k = keys[i];
			const Variant rv = ends[keys[i]];
			if (rv.get_type() != Variant::ARRAY) {
				continue;
			}
			const Array arr = rv;
			std::vector<RailEndDef> vec;
			vec.reserve(static_cast<size_t>(arr.size()));
			for (int64_t j = 0; j < arr.size(); ++j) {
				if (arr[j].get_type() != Variant::ARRAY) {
					continue;
				}
				const Array ea = arr[j];
				if (ea.size() < 3) {
					continue;
				}
				RailEndDef d;
				d.dx = static_cast<float>(ea[0]);
				d.dy = static_cast<float>(ea[1]);
				d.dir = static_cast<int32_t>(ea[2]);
				d.layer = 0;
				vec.push_back(d);
			}
			_rail_ends[k] = std::move(vec);
		}
	}

	const Variant ramp_var = p_data.get("ramp", Variant());
	if (ramp_var.get_type() == Variant::ARRAY) {
		const Array rarr = ramp_var;
		_rail_ramp_ends.reserve(static_cast<size_t>(rarr.size()));
		for (int64_t j = 0; j < rarr.size(); ++j) {
			if (rarr[j].get_type() != Variant::ARRAY) {
				continue;
			}
			const Array ea = rarr[j];
			if (ea.size() < 4) {
				continue;
			}
			RailEndDef d;
			d.dx = static_cast<float>(ea[0]);
			d.dy = static_cast<float>(ea[1]);
			d.dir = static_cast<int32_t>(ea[2]);
			d.layer = static_cast<int32_t>(ea[3]);
			_rail_ramp_ends.push_back(d);
		}
	}

	const Variant sig_var = p_data.get("signals", Variant());
	if (sig_var.get_type() == Variant::DICTIONARY) {
		const Dictionary sigs = sig_var;
		for (int32_t d = 0; d < 16; ++d) {
			const Variant sv = sigs.get(String::num_int64(d), Variant());
			if (sv.get_type() != Variant::ARRAY) {
				continue;
			}
			const Array sarr = sv;
			std::vector<RailSignalOffset> &dst = _rail_signals[static_cast<size_t>(d)];
			dst.reserve(static_cast<size_t>(sarr.size()));
			for (int64_t j = 0; j < sarr.size(); ++j) {
				if (sarr[j].get_type() != Variant::ARRAY) {
					continue;
				}
				const Array sa = sarr[j];
				if (sa.size() < 3) {
					continue;
				}
				RailSignalOffset off;
				off.dx = static_cast<float>(sa[0]);
				off.dy = static_cast<float>(sa[1]);
				off.dir = static_cast<int32_t>(sa[2]);
				dst.push_back(off);
			}
		}
	}
	_rail_data_loaded = true;
}

Array BlueprintPreviewNative::rail_ends_for(const String &p_rail_type, int32_t p_dir, Vector2 p_pos) const {
	Array out;
	if (p_rail_type == "rail-ramp") {
		const int32_t turns = posmod_i(p_dir, 16) / 4;
		for (const RailEndDef &e : _rail_ramp_ends) {
			Vector2 off(e.dx, e.dy);
			for (int32_t t = 0; t < turns; ++t) {
				off = Vector2(-off.y, off.x);
			}
			Array row;
			row.resize(3);
			row[0] = p_pos + off;
			row[1] = posmod_i(e.dir + p_dir, 16);
			row[2] = e.layer;
			out.append(row);
		}
		return out;
	}
	const int32_t el = p_rail_type.begins_with("elevated-") ? 1 : 0;
	String base = rail_base_name(p_rail_type);
	if (base == "legacy-straight-rail") {
		base = "straight-rail";
	} else if (base == "legacy-curved-rail") {
		base = "curved-rail-a";
	}
	const String key = base + "/" + String::num_int64(p_dir);
	auto it = _rail_ends.find(key);
	if (it == _rail_ends.end() && (base == "straight-rail" || base == "half-diagonal-rail")) {
		const String key8 = base + "/" + String::num_int64(posmod_i(p_dir, 8));
		it = _rail_ends.find(key8);
	}
	if (it != _rail_ends.end()) {
		for (const RailEndDef &e : it->second) {
			Array row;
			row.resize(3);
			row[0] = p_pos + Vector2(e.dx, e.dy);
			row[1] = e.dir;
			row[2] = el;
			out.append(row);
		}
	}
	return out;
}

bool BlueprintPreviewNative::rail_ramp_blocks_spot(Vector2 p_ramp_pos, int32_t p_ramp_dir,
		Vector2 p_spos, Vector2 p_half) const {
	const double ang = static_cast<double>(p_ramp_dir) / 16.0 * 6.28318530717958647692;
	const Vector2 uphill(static_cast<float>(std::sin(ang)), static_cast<float>(-std::cos(ang)));
	const Vector2 side(-uphill.y, uphill.x);
	const Vector2 rel = p_spos - p_ramp_pos;
	const float along = std::abs(rel.dot(uphill));
	const float across = std::abs(rel.dot(side));
	return across < 0.7f + p_half.x && along < 7.95f + p_half.y;
}

Array BlueprintPreviewNative::rail_collect_spot_candidates(const Array &p_rails, bool p_is_stop) const {
	std::unordered_set<int64_t> seen;
	Array out;
	for (int64_t i = 0; i < p_rails.size(); ++i) {
		const Array pair = p_rails[i];
		if (pair.size() < 2) {
			continue;
		}
		Object *rec = Object::cast_to<Object>(pair[0]);
		Object *proto = Object::cast_to<Object>(pair[1]);
		if (rec == nullptr || proto == nullptr) {
			continue;
		}
		const String ptype = proto->get("type");
		const int32_t rdir = static_cast<int32_t>(rec->get("dir"));
		const Vector2 rpos = rec->get("pos");
		if (p_is_stop) {
			if (ptype != "straight-rail" && ptype != "legacy-straight-rail") {
				continue;
			}
			const int32_t d8 = posmod_i(rdir, 8);
			Vector2 cpos[2];
			int32_t cdir[2];
			int32_t nc = 0;
			if (d8 == 0) {
				cpos[0] = rpos + Vector2(2.0f, 0.0f);
				cdir[0] = 0;
				cpos[1] = rpos + Vector2(-2.0f, 0.0f);
				cdir[1] = 8;
				nc = 2;
			} else if (d8 == 4) {
				cpos[0] = rpos + Vector2(0.0f, 2.0f);
				cdir[0] = 4;
				cpos[1] = rpos + Vector2(0.0f, -2.0f);
				cdir[1] = 12;
				nc = 2;
			}
			for (int32_t ci = 0; ci < nc; ++ci) {
				const int32_t x2 = round_i(static_cast<double>(cpos[ci].x) * 2.0);
				const int32_t y2 = round_i(static_cast<double>(cpos[ci].y) * 2.0);
				const int64_t skey = pack_i32_3(x2, y2, cdir[ci] << 1);
				if (seen.insert(skey).second) {
					Array row;
					row.resize(3);
					row[0] = cpos[ci];
					row[1] = cdir[ci];
					row[2] = 0;
					out.append(row);
				}
			}
		} else {
			const Array ends = rail_ends_for(ptype, rdir, rpos);
			for (int64_t ei = 0; ei < ends.size(); ++ei) {
				const Array end_info = ends[ei];
				const Vector2 end_pos = end_info[0];
				const int32_t edir = posmod_i(static_cast<int32_t>(end_info[1]), 16);
				const int32_t el = static_cast<int32_t>(end_info[2]);
				for (const RailSignalOffset &so : _rail_signals[static_cast<size_t>(edir)]) {
					const Vector2 spos = end_pos + Vector2(so.dx, so.dy);
					const int32_t x2 = round_i(static_cast<double>(spos.x) * 2.0);
					const int32_t y2 = round_i(static_cast<double>(spos.y) * 2.0);
					const int64_t skey = pack_i32_3(x2, y2, (so.dir << 1) | (el & 1));
					if (seen.insert(skey).second) {
						Array row;
						row.resize(3);
						row[0] = spos;
						row[1] = so.dir;
						row[2] = el;
						out.append(row);
					}
				}
			}
		}
	}
	return out;
}

Array BlueprintPreviewNative::rail_outline_marks(const Array &p_spots, Vector2 p_at, bool p_is_stop,
		bool p_has_active, Vector2 p_active_pos, int32_t p_active_el, float p_elevated_y) const {
	struct NearSpot {
		float d2;
		Vector2 pos;
		int32_t el;
	};
	std::vector<NearSpot> near;
	near.reserve(static_cast<size_t>(p_spots.size()));
	const float r_sq = kOutlineRadius * kOutlineRadius;
	for (int64_t i = 0; i < p_spots.size(); ++i) {
		const Dictionary sp = p_spots[i];
		if (static_cast<int32_t>(sp.get("status", -1)) != 0) {
			continue;
		}
		const Vector2 spos = sp["pos"];
		const float d2 = spos.distance_squared_to(p_at);
		if (d2 <= r_sq) {
			near.push_back({d2, spos, static_cast<int32_t>(sp["el"])});
		}
	}
	std::stable_sort(near.begin(), near.end(), [](const NearSpot &a, const NearSpot &b) {
		return a.d2 < b.d2;
	});
	const Vector2 half = p_is_stop ? Vector2(0.9f, 0.9f) : Vector2(0.42f, 0.42f);
	const Color spot_fill(0.25f, 0.9f, 0.35f, 0.18f);
	const Color spot_edge(0.25f, 0.9f, 0.35f, 0.85f);
	const Color spot_active(0.45f, 1.0f, 0.55f, 0.98f);
	Array marks;
	std::unordered_set<int64_t> seen_tiles;
	for (const NearSpot &entry : near) {
		if (marks.size() >= kMaxOutlines) {
			break;
		}
		const int32_t x2 = round_i(static_cast<double>(entry.pos.x) * 2.0);
		const int32_t y2 = round_i(static_cast<double>(entry.pos.y) * 2.0);
		const int64_t tkey = pack_i32_3(x2, y2, entry.el);
		if (!seen_tiles.insert(tkey).second) {
			continue;
		}
		const bool is_active = p_has_active && entry.el == p_active_el
				&& entry.pos.distance_squared_to(p_active_pos) < 0.04f;
		const float y = (entry.el == 1) ? p_elevated_y : 0.0f;
		marks.append(make_area_mark(Rect2(entry.pos - half, half * 2.0f), spot_fill,
				is_active ? spot_active : spot_edge, y, true));
	}
	return marks;
}

Dictionary BlueprintPreviewNative::rail_solve_blocks(Object *p_world, const Array &p_real_rails,
		const Array &p_real_signals, Vector2 p_at, float p_elevated_y, bool p_anchors_on,
		const Dictionary &p_bridge_cache, const Array &p_last_query_units,
		const Array &p_last_query_rev, int64_t p_last_query_msec, int64_t p_now_msec) const {
	Dictionary out;
	if (p_world == nullptr || p_real_rails.is_empty()) {
		out["marks"] = Array();
		return out;
	}

	struct RailItem {
		int64_t unit = 0;
		Vector2 pos;
		int32_t dir = 0;
		Vector2i chunk;
		String type;
		bool is_ramp = false;
		bool is_elev = false;
		bool is_straight_or_leg = false;
		struct EndInfo {
			Vector2 pos;
			int32_t dir = 0;
			int32_t el = 0;
			bool has_sig = false;
		};
		std::vector<EndInfo> ends;
	};

	std::vector<RailItem> rails;
	rails.reserve(static_cast<size_t>(p_real_rails.size()));
	for (int64_t i = 0; i < p_real_rails.size(); ++i) {
		const Array pair = p_real_rails[i];
		if (pair.size() < 2) {
			continue;
		}
		Object *rec = Object::cast_to<Object>(pair[0]);
		Object *proto = Object::cast_to<Object>(pair[1]);
		if (rec == nullptr || proto == nullptr) {
			continue;
		}
		const String ptype = proto->get("type");
		const Vector2 rpos = rec->get("pos");
		const float lim = kBlockRadius + (ptype == "rail-ramp" ? 8.0f : 0.0f);
		if (rpos.distance_squared_to(p_at) > lim * lim) {
			continue;
		}
		RailItem item;
		item.unit = static_cast<int64_t>(rec->get("unit"));
		item.pos = rpos;
		item.dir = static_cast<int32_t>(rec->get("dir"));
		item.chunk = rec->get("chunk");
		item.type = ptype;
		item.is_ramp = (ptype == "rail-ramp");
		item.is_elev = ptype.begins_with("elevated-");
		item.is_straight_or_leg = (ptype == "straight-rail" || ptype == "legacy-straight-rail");
		rails.push_back(std::move(item));
	}
	if (rails.empty()) {
		out["marks"] = Array();
		return out;
	}

	std::unordered_set<int64_t> signal_lookup;
	signal_lookup.reserve(static_cast<size_t>(p_real_signals.size()) * 2u + 1u);
	for (int64_t i = 0; i < p_real_signals.size(); ++i) {
		Object *sig = Object::cast_to<Object>(p_real_signals[i]);
		if (sig == nullptr) {
			continue;
		}
		const Variant ex = sig->get("extra");
		const int32_t sel = (ex.get_type() == Variant::DICTIONARY && Dictionary(ex).has("el")) ? 1 : 0;
		const Vector2 spos = sig->get("pos");
		const int64_t sk = pack_i32_3(round_i(static_cast<double>(spos.x) * 2.0),
				round_i(static_cast<double>(spos.y) * 2.0), sel);
		signal_lookup.insert(sk);
	}

	struct JointEntry {
		int32_t rail_idx = 0;
		int32_t edir = 0;
		bool has_sig = false;
	};
	std::unordered_map<int64_t, std::vector<JointEntry>> by_joint;
	const int32_t n = static_cast<int32_t>(rails.size());
	for (int32_t i = 0; i < n; ++i) {
		RailItem &ri = rails[static_cast<size_t>(i)];
		const Array ends = rail_ends_for(ri.type, ri.dir, ri.pos);
		ri.ends.reserve(static_cast<size_t>(ends.size()));
		for (int64_t ei = 0; ei < ends.size(); ++ei) {
			const Array e = ends[ei];
			const Vector2 epos = e[0];
			const int32_t edir = posmod_i(static_cast<int32_t>(e[1]), 16);
			const int32_t el = static_cast<int32_t>(e[2]);
			bool has_sig = false;
			for (const RailSignalOffset &so : _rail_signals[static_cast<size_t>(edir)]) {
				const Vector2 spos = epos + Vector2(so.dx, so.dy);
				const int64_t sk = pack_i32_3(round_i(static_cast<double>(spos.x) * 2.0),
						round_i(static_cast<double>(spos.y) * 2.0), el);
				if (signal_lookup.find(sk) != signal_lookup.end()) {
					has_sig = true;
					break;
				}
			}
			ri.ends.push_back({epos, edir, el, has_sig});
			const int64_t jk = pack_i32_3(round_i(static_cast<double>(epos.x) * 2.0),
					round_i(static_cast<double>(epos.y) * 2.0), el);
			by_joint[jk].push_back({i, edir, has_sig});
		}
	}

	std::vector<std::vector<int32_t>> open_adj(static_cast<size_t>(n));
	std::vector<std::vector<int32_t>> sig_adj(static_cast<size_t>(n));
	std::vector<std::unordered_set<int32_t>> direct_neighbors(static_cast<size_t>(n));
	std::vector<uint8_t> is_complex(static_cast<size_t>(n), 0);

	for (const auto &kv : by_joint) {
		const std::vector<JointEntry> &list = kv.second;
		int32_t dir_counts[16] = {};
		bool fork_here = (list.size() > 2);
		for (const JointEntry &entry : list) {
			if (++dir_counts[entry.edir] > 1) {
				fork_here = true;
			}
		}
		if (fork_here) {
			for (const JointEntry &entry : list) {
				is_complex[static_cast<size_t>(entry.rail_idx)] = 1;
			}
		}
		for (size_t a = 0; a < list.size(); ++a) {
			const JointEntry &ea = list[a];
			for (size_t b = a + 1; b < list.size(); ++b) {
				const JointEntry &eb = list[b];
				if (posmod_i(ea.edir + 8, 16) != eb.edir) {
					continue;
				}
				direct_neighbors[static_cast<size_t>(ea.rail_idx)].insert(eb.rail_idx);
				direct_neighbors[static_cast<size_t>(eb.rail_idx)].insert(ea.rail_idx);
				if (ea.has_sig || eb.has_sig) {
					sig_adj[static_cast<size_t>(ea.rail_idx)].push_back(eb.rail_idx);
					sig_adj[static_cast<size_t>(eb.rail_idx)].push_back(ea.rail_idx);
				} else {
					open_adj[static_cast<size_t>(ea.rail_idx)].push_back(eb.rail_idx);
					open_adj[static_cast<size_t>(eb.rail_idx)].push_back(ea.rail_idx);
				}
			}
		}
	}

	for (int32_t i = 0; i < n; ++i) {
		const RailItem &ri = rails[static_cast<size_t>(i)];
		for (int32_t j = i + 1; j < n; ++j) {
			const RailItem &rj = rails[static_cast<size_t>(j)];
			if (!ri.is_ramp && !rj.is_ramp && ri.is_elev != rj.is_elev) {
				continue;
			}
			if (ri.pos.distance_squared_to(rj.pos) > 9.0f) {
				continue;
			}
			if (direct_neighbors[static_cast<size_t>(i)].find(j) != direct_neighbors[static_cast<size_t>(i)].end()) {
				continue;
			}
			const bool same_straight = ri.is_straight_or_leg && rj.is_straight_or_leg
					&& posmod_i(ri.dir, 8) == posmod_i(rj.dir, 8);
			const bool same_elev = (ri.type == "elevated-straight-rail") && (rj.type == "elevated-straight-rail")
					&& posmod_i(ri.dir, 8) == posmod_i(rj.dir, 8);
			if (!same_straight && !same_elev) {
				is_complex[static_cast<size_t>(i)] = 1;
				is_complex[static_cast<size_t>(j)] = 1;
			}
		}
	}

	std::vector<int32_t> comp_id(static_cast<size_t>(n), -1);
	std::vector<uint8_t> comp_complex;
	std::vector<std::vector<int32_t>> comp_rails;
	std::vector<int32_t> queue;
	for (int32_t i = 0; i < n; ++i) {
		if (comp_id[static_cast<size_t>(i)] >= 0) {
			continue;
		}
		const int32_t cid = static_cast<int32_t>(comp_complex.size());
		queue.clear();
		queue.push_back(i);
		comp_id[static_cast<size_t>(i)] = cid;
		size_t head = 0;
		bool cpx = false;
		std::vector<int32_t> members;
		while (head < queue.size()) {
			const int32_t cur = queue[head++];
			members.push_back(cur);
			if (is_complex[static_cast<size_t>(cur)] != 0) {
				cpx = true;
			}
			for (int32_t nbi : open_adj[static_cast<size_t>(cur)]) {
				if (comp_id[static_cast<size_t>(nbi)] < 0) {
					comp_id[static_cast<size_t>(nbi)] = cid;
					queue.push_back(nbi);
				}
			}
		}
		comp_complex.push_back(cpx ? 1 : 0);
		comp_rails.push_back(std::move(members));
	}

	const Variant chunks_var = p_world->get("chunks");
	const Dictionary chunks = (chunks_var.get_type() == Variant::DICTIONARY) ? Dictionary(chunks_var) : Dictionary();

	std::vector<int64_t> query_units;
	std::unordered_set<int64_t> chunk_set;
	std::vector<Vector2i> chunk_keys;
	for (size_t cid = 0; cid < comp_complex.size(); ++cid) {
		if (comp_complex[cid] == 0) {
			continue;
		}
		for (int32_t idx : comp_rails[cid]) {
			const RailItem &ri = rails[static_cast<size_t>(idx)];
			if (ri.unit > 0) {
				query_units.push_back(ri.unit);
			}
			for (int32_t dy = -1; dy <= 1; ++dy) {
				for (int32_t dx = -1; dx <= 1; ++dx) {
					const Vector2i cc(ri.chunk.x + dx, ri.chunk.y + dy);
					if (chunks.has(cc)) {
						const int64_t ck = pack_i32(cc.x, cc.y);
						if (chunk_set.insert(ck).second) {
							chunk_keys.push_back(cc);
						}
					}
				}
			}
		}
	}

	Array chunk_rev_sig;
	Array send_batch;
	if (!query_units.empty()) {
		std::sort(query_units.begin(), query_units.end());
		std::sort(chunk_keys.begin(), chunk_keys.end(), [](const Vector2i &a, const Vector2i &b) {
			return a.y < b.y || (a.y == b.y && a.x < b.x);
		});
		chunk_rev_sig.resize(static_cast<int64_t>(chunk_keys.size()));
		for (size_t ci = 0; ci < chunk_keys.size(); ++ci) {
			const Vector2i &cc = chunk_keys[ci];
			Object *cv = Object::cast_to<Object>(chunks.get(cc, Variant()));
			Array row;
			row.resize(3);
			row[0] = cc.x;
			row[1] = cc.y;
			row[2] = (cv != nullptr) ? static_cast<int64_t>(cv->get("content_rev")) : -1;
			chunk_rev_sig[static_cast<int64_t>(ci)] = row;
		}

		std::vector<int64_t> missing;
		for (int64_t u : query_units) {
			const Variant cached_v = p_bridge_cache.get(u, Variant());
			if (cached_v.get_type() != Variant::ARRAY) {
				missing.push_back(u);
			} else {
				const Array cached = cached_v;
				if (cached.size() < 2 || cached[1] != chunk_rev_sig) {
					missing.push_back(u);
				}
			}
		}

		if (!missing.empty()) {
			Array batch;
			if (p_anchors_on) {
				std::unordered_set<int64_t> anchored;
				for (int64_t u : query_units) {
					if (static_cast<int32_t>(anchored.size()) >= kMaxAnchors) {
						break;
					}
					const Variant cached_a_v = p_bridge_cache.get(u, Variant());
					if (cached_a_v.get_type() == Variant::ARRAY) {
						const Array cached_a = cached_a_v;
						if (cached_a.size() >= 2 && cached_a[1] == chunk_rev_sig) {
							const int64_t aid = static_cast<int64_t>(cached_a[0]);
							if (anchored.insert(aid).second) {
								batch.append(u);
							}
						}
					}
				}
			}
			const int32_t room = std::max(0, kMaxQueryUnits - static_cast<int32_t>(batch.size()));
			const int32_t take = std::min(room, static_cast<int32_t>(missing.size()));
			for (int32_t mi = 0; mi < take; ++mi) {
				batch.append(missing[static_cast<size_t>(mi)]);
			}
			if (batch != p_last_query_units || chunk_rev_sig != p_last_query_rev
					|| (p_now_msec - p_last_query_msec) > kQueryCooldownMsec) {
				send_batch = batch;
			}
		}
	}

	std::vector<String> block_keys;
	block_keys.reserve(static_cast<size_t>(n));
	for (int32_t i = 0; i < n; ++i) {
		const int32_t cid = comp_id[static_cast<size_t>(i)];
		const RailItem &ri = rails[static_cast<size_t>(i)];
		bool used_cache = false;
		if (comp_complex[static_cast<size_t>(cid)] != 0 && ri.unit > 0) {
			const Variant cached_v = p_bridge_cache.get(ri.unit, Variant());
			if (cached_v.get_type() == Variant::ARRAY) {
				const Array cached = cached_v;
				if (cached.size() >= 2 && cached[1] == chunk_rev_sig) {
					block_keys.push_back("b:" + String::num_int64(static_cast<int64_t>(cached[0])));
					used_cache = true;
				}
			}
		}
		if (!used_cache) {
			block_keys.push_back("c:" + String::num_int64(cid));
		}
	}

	std::unordered_map<String, std::unordered_set<String, GodotStringHash>, GodotStringHash> blk_adj;
	for (int32_t i = 0; i < n; ++i) {
		const String &bi = block_keys[static_cast<size_t>(i)];
		std::unordered_set<String, GodotStringHash> &aset = blk_adj[bi];
		for (int32_t j : sig_adj[static_cast<size_t>(i)]) {
			const String &bj = block_keys[static_cast<size_t>(j)];
			if (bi != bj) {
				aset.insert(bj);
			}
		}
	}

	std::vector<String> sorted_blks;
	sorted_blks.reserve(blk_adj.size());
	for (const auto &kv : blk_adj) {
		sorted_blks.push_back(kv.first);
	}
	std::sort(sorted_blks.begin(), sorted_blks.end());

	static const Color kBlockColors[8] = {
		Color(0.15f, 0.92f, 0.95f, 0.85f),
		Color(0.95f, 0.88f, 0.15f, 0.85f),
		Color(0.95f, 0.25f, 0.85f, 0.85f),
		Color(0.25f, 0.55f, 1.0f, 0.85f),
		Color(1.0f, 0.55f, 0.12f, 0.85f),
		Color(0.65f, 0.35f, 1.0f, 0.85f),
		Color(0.30f, 0.95f, 0.45f, 0.85f),
		Color(1.0f, 0.45f, 0.65f, 0.85f),
	};
	constexpr int32_t kPalN = 8;
	std::unordered_map<String, int32_t, GodotStringHash> blk_color;
	for (const String &bk : sorted_blks) {
		bool used[kPalN] = {};
		for (const String &nbk : blk_adj[bk]) {
			auto cit = blk_color.find(nbk);
			if (cit != blk_color.end() && cit->second >= 0 && cit->second < kPalN) {
				used[cit->second] = true;
			}
		}
		const int32_t pref = static_cast<int32_t>(bk.hash() % static_cast<uint32_t>(kPalN));
		int32_t chosen = pref;
		if (used[pref]) {
			for (int32_t k = 0; k < kPalN; ++k) {
				const int32_t try_c = (pref + k) % kPalN;
				if (!used[try_c]) {
					chosen = try_c;
					break;
				}
			}
		}
		blk_color[bk] = chosen;
	}

	Array marks;
	for (int32_t i = 0; i < n; ++i) {
		const RailItem &ri = rails[static_cast<size_t>(i)];
		if (ri.ends.size() < 2) {
			continue;
		}
		const Vector2 p0 = ri.ends[0].pos;
		const Vector2 p1 = ri.ends[1].pos;
		const float y0 = (ri.ends[0].el == 1) ? p_elevated_y : 0.0f;
		const float y1 = (ri.ends[1].el == 1) ? p_elevated_y : 0.0f;
		int32_t ci = 0;
		auto cit = blk_color.find(block_keys[static_cast<size_t>(i)]);
		if (cit != blk_color.end()) {
			ci = cit->second;
		}
		const Color &col = kBlockColors[ci];
		const String base = rail_base_name(ri.type);
		if (is_curved_rail_base(base)) {
			const float ym = (y0 + y1) * 0.5f;
			marks.append(make_line_mark(p0, ri.pos, col, kRailLineWidth, y0, ym));
			marks.append(make_line_mark(ri.pos, p1, col, kRailLineWidth, ym, y1));
		} else {
			marks.append(make_line_mark(p0, p1, col, kRailLineWidth, y0, y1));
		}
	}

	out["marks"] = marks;
	out["send_batch"] = send_batch;
	out["chunk_rev_sig"] = chunk_rev_sig;
	return out;
}

void BlueprintPreviewNative::_bind_methods() {
	// Blueprint Preview
	ClassDB::bind_method(D_METHOD("bp_begin", "entries", "tiles", "turn", "mirror", "protos"), &BlueprintPreviewNative::bp_begin);
	ClassDB::bind_method(D_METHOD("bp_step_place", "from", "count"), &BlueprintPreviewNative::bp_step_place);
	ClassDB::bind_method(D_METHOD("bp_step_extra", "from", "count", "fluid_ports"), &BlueprintPreviewNative::bp_step_extra);
	ClassDB::bind_method(D_METHOD("bp_get_build_slice", "from", "count"), &BlueprintPreviewNative::bp_get_build_slice);
	ClassDB::bind_method(D_METHOD("bp_get_alt_entries"), &BlueprintPreviewNative::bp_get_alt_entries);
	ClassDB::bind_method(D_METHOD("bp_pack_transforms", "xforms", "from", "count"), &BlueprintPreviewNative::bp_pack_transforms, DEFVAL(0), DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("bp_tile_transforms_packed", "tiles", "turn", "mirror"), &BlueprintPreviewNative::bp_tile_transforms_packed);
	ClassDB::bind_method(D_METHOD("bp_set_check_items", "items", "protos", "replace_groups", "xprops"), &BlueprintPreviewNative::bp_set_check_items);
	ClassDB::bind_method(D_METHOD("bp_check_step", "world", "centre", "mode", "check_i", "check_left", "deadline_usec", "xprops", "refused", "can_decon_cliffs"), &BlueprintPreviewNative::bp_check_step, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("bp_on_changed", "chunk"), &BlueprintPreviewNative::bp_on_changed);
	ClassDB::bind_method(D_METHOD("bp_clear_index"), &BlueprintPreviewNative::bp_clear_index);
	ClassDB::bind_method(D_METHOD("bp_reset_check"), &BlueprintPreviewNative::bp_reset_check);

	// Drag Build
	ClassDB::bind_method(D_METHOD("drag_follow_step", "d", "heading"), &BlueprintPreviewNative::drag_follow_step);
	ClassDB::bind_method(D_METHOD("drag_wall_step", "d"), &BlueprintPreviewNative::drag_wall_step);
	ClassDB::bind_method(D_METHOD("drag_aim", "tile", "size"), &BlueprintPreviewNative::drag_aim);
	ClassDB::bind_method(D_METHOD("drag_overlaps", "a", "b", "size"), &BlueprintPreviewNative::drag_overlaps);
	ClassDB::bind_method(D_METHOD("drag_size_for", "tile_size", "dir"), &BlueprintPreviewNative::drag_size_for);
	ClassDB::bind_method(D_METHOD("drag_pole_interp", "from", "to"), &BlueprintPreviewNative::drag_pole_interp);
	ClassDB::bind_method(D_METHOD("drag_wall_path", "cur", "target", "budget", "walled"), &BlueprintPreviewNative::drag_wall_path);
	ClassDB::bind_method(D_METHOD("drag_pipe_steps", "cur", "target", "budget"), &BlueprintPreviewNative::drag_pipe_steps);
	ClassDB::bind_method(D_METHOD("drag_belt_follow_steps", "cur", "target", "heading", "budget"), &BlueprintPreviewNative::drag_belt_follow_steps);
	ClassDB::bind_method(D_METHOD("drag_line_steps", "cur", "target", "axis", "budget"), &BlueprintPreviewNative::drag_line_steps);
	ClassDB::bind_method(D_METHOD("drag_pole_eval", "path", "line_last", "size", "reach", "is_pole", "blocked", "exact", "pole_last_pos", "pole_last_wire"), &BlueprintPreviewNative::drag_pole_eval, DEFVAL(false), DEFVAL(Vector2()), DEFVAL(0.0f));

	// Rail Blocks
	ClassDB::bind_method(D_METHOD("rail_set_data", "data"), &BlueprintPreviewNative::rail_set_data);
	ClassDB::bind_method(D_METHOD("rail_has_data"), &BlueprintPreviewNative::rail_has_data);
	ClassDB::bind_method(D_METHOD("rail_ends_for", "rail_type", "dir", "pos"), &BlueprintPreviewNative::rail_ends_for);
	ClassDB::bind_method(D_METHOD("rail_ramp_blocks_spot", "ramp_pos", "ramp_dir", "spos", "half"), &BlueprintPreviewNative::rail_ramp_blocks_spot);
	ClassDB::bind_method(D_METHOD("rail_collect_spot_candidates", "rails", "is_stop"), &BlueprintPreviewNative::rail_collect_spot_candidates);
	ClassDB::bind_method(D_METHOD("rail_outline_marks", "spots", "at", "is_stop", "has_active", "active_pos", "active_el", "elevated_y"), &BlueprintPreviewNative::rail_outline_marks);
	ClassDB::bind_method(D_METHOD("rail_solve_blocks", "world", "real_rails", "real_signals", "at", "elevated_y", "anchors_on", "bridge_cache", "last_query_units", "last_query_rev", "last_query_msec", "now_msec"), &BlueprintPreviewNative::rail_solve_blocks);
}

} // namespace godot
