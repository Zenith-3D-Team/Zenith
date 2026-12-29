// See chunk_build_native.h. GPL-3.0-or-later, like the rest of Zenith.
#include "chunk_build_native.h"
#include "dict_set.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/templates/hash_map.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector2.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <vector>

using namespace godot;

void ChunkBuildNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("pack_buffer", "xforms", "colors", "custom", "upright"), &ChunkBuildNative::pack_buffer);
	ClassDB::bind_method(D_METHOD("box_bounds", "box", "xforms"), &ChunkBuildNative::box_bounds);
	ClassDB::bind_method(D_METHOD("collect_rows", "recs", "from", "to", "ctx", "keep", "merge", "far"), &ChunkBuildNative::collect_rows);
	ClassDB::bind_method(D_METHOD("shape_base", "rec", "ore", "allow_cb", "allow_col", "walk_extras"),
			&ChunkBuildNative::shape_base, DEFVAL(false), DEFVAL(false), DEFVAL(false), DEFVAL(false));
	ClassDB::bind_method(D_METHOD("shape_key", "rec", "count", "ore", "allow_cb", "allow_col", "walk_extras"),
			&ChunkBuildNative::shape_key, DEFVAL(false), DEFVAL(false), DEFVAL(false), DEFVAL(false));
	ClassDB::bind_method(D_METHOD("tree_xform", "fixed", "pos", "looks", "yaws", "tv"), &ChunkBuildNative::tree_xform, DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("walk_ext"), &ChunkBuildNative::walk_ext);
	ClassDB::bind_method(D_METHOD("walk_extras"), &ChunkBuildNative::walk_extras);
	ClassDB::bind_method(D_METHOD("stack_tip", "surfaces"), &ChunkBuildNative::stack_tip);
	ClassDB::bind_method(D_METHOD("records_with", "entities", "key"), &ChunkBuildNative::records_with);
	ClassDB::bind_method(D_METHOD("records_of", "entities", "protos"), &ChunkBuildNative::records_of);
}

// --walk-shape: a record's shape key, an exact packed int of what picks its model and its transform
// (chunk_view.gd _walk_rec, model_library.gd model_name / turn_dir / placed / pick_variant). Bits:
// proto id 0-19, dir 20-23, s 24-25, u 26-27, pc 28-34, pw 35, wc 36-41, wg 42-46, el 47, zv 48, the variant
// index 49-55 (shape_key), mi 56. Any value it can't pack exactly, or an extra key not on the list of those
// known not to change the model, leaves the record to GDScript (-1).
namespace {
const int SHAPE_VIDX_SHIFT = 49;
const int64_t SHAPE_HAS_ZV = int64_t(1) << 48;

// An int extra value as GDScript's int() reads it (an int, or a float from JSON), or false.
bool shape_int(const Variant &v, int64_t &out) {
	if (v.get_type() == Variant::INT) {
		out = v;
		return true;
	}
	if (v.get_type() == Variant::FLOAT) {
		const double d = v;
		if (!(d > -1e15 && d < 1e15)) {
			return false;
		}
		out = (int64_t)d; // truncated, as int(float)
		return true;
	}
	return false;
}

// The base key (all but the variant index), -1 when not packable; `seed` set when it has a VARIANT_KEY.
int64_t shape_base_of(int64_t pid, int64_t dir, const Dictionary &extra, bool &has_zv, int64_t &seed, bool ore = false,
		bool allow_cb = false, bool allow_col = false, bool walk_extras = false) {
	has_zv = false;
	seed = 0;
	if (pid < 0 || pid >= (int64_t(1) << 20) || dir < 0 || dir > 15) {
		return -1;
	}
	int64_t key = pid | (dir << 20);
	if (extra.is_empty()) {
		return key;
	}
	const Array ks = extra.keys();
	for (int i = 0; i < (int)ks.size(); i++) {
		const Variant kv = ks[i];
		if (kv.get_type() != Variant::STRING) {
			return -1;
		}
		const String k = kv;
		// Keys known not to change the model, its transform, rings or belt kind (docs/PROTOCOL.md "entity
		// record"; model_library.gd / chunk_view.gd read none of them for those): quality, wires, the
		// deconstruct / upgrade marks, a stop's name, Alt-mode icons, fluid arrows, lamp and signal hints, a
		// combinator's operation (combinator_displays.gd draws it), and
		// world.gd's own `pc_mod` (set on every bridge record with `pc`: pipeline_marks.gd reads it, no model
		// does). Checked before the length test, so a longer ignored key keeps the shape path.
		if (ore && k == "a") {
			continue; // --native-walk-ext: an ore tile's amount only sets its height (its own transform, not its shape)
		}
		if (k == "q" || k == "w" || k == "r" || k == "g" || k == "d" || k == "up" || k == "upq" || k == "n" || k == "ai" || k == "fa"
				|| k == "fc" || k == "lp" || k == "lc" || k == "sg" || k == "pc_mod" || k == "wn" || k == "wf"
				|| k == "op" || k == "tv" || k == "er") { // (tv: a tree's own transform; er: wagon_arms.gd)
			continue;
		}
		if (walk_extras && (k == "spr" || k == "dpm")) {
			continue; // --native-walk-extras: splitter priority, display panel text ("mi" is in the key, below)
		}
		if ((allow_cb && k == "cb") || (allow_col && k == "col")) {
			continue;
		}
		if (k.length() < 1 || k.length() > 3) {
			return -1;
		}
		const Variant v = extra[kv];
		int64_t n = 0;
		if (k == "s") {
			if (v.get_type() != Variant::STRING) {
				return -1;
			}
			const String s = v;
			const int64_t c = s == "s" ? 1 : (s == "l" ? 2 : (s == "r" ? 3 : 0));
			if (c == 0) {
				return -1;
			}
			key |= c << 24;
		} else if (k == "u") {
			if (v.get_type() != Variant::STRING) {
				return -1;
			}
			const String s = v;
			const int64_t c = s == "i" ? 1 : (s == "o" ? 2 : 0);
			if (c == 0) {
				return -1;
			}
			key |= c << 26;
		} else if (k == "pc") {
			if (!shape_int(v, n) || n < 0 || n > 126) {
				return -1;
			}
			key |= (n + 1) << 28;
		} else if (k == "pw") {
			key |= int64_t(1) << 35;
		} else if (k == "wc") {
			if (!shape_int(v, n) || n < 0 || n > 62) {
				return -1;
			}
			key |= (n + 1) << 36;
		} else if (k == "wg") {
			if (!shape_int(v, n) || n < 0 || n > 30) {
				return -1;
			}
			key |= (n + 1) << 42;
		} else if (k == "el") {
			key |= int64_t(1) << 47;
		} else if (k == "mi") {
			key |= int64_t(1) << 56; // flipped: its own model for some (mirrored_models.gd)
		} else if (k == "zv") {
			if (v.get_type() != Variant::INT) {
				return -1;
			}
			seed = v;
			has_zv = true;
			key |= SHAPE_HAS_ZV;
		} else {
			return -1; // unknown: GDScript
		}
	}
	return key;
}

// The full key from a base and the variant count (ModelPacks.variant_pick), -1 when it doesn't fit.
int64_t shape_full(int64_t base, bool has_zv, int64_t seed, int64_t count) {
	if (base < 0) {
		return -1;
	}
	if (!has_zv) {
		return base;
	}
	const int64_t vidx = count < 2 ? 0 : ((seed >> 4) & 0xffff) % count;
	if (vidx < 0 || vidx > 127) {
		return -1;
	}
	return base | (vidx << SHAPE_VIDX_SHIFT);
}
} // namespace

Array ChunkBuildNative::records_with(const Dictionary &entities, const String &key) const {
	static const StringName s_extra("extra");
	Array out;
	const Array recs = entities.values();
	for (int64_t i = 0; i < recs.size(); i++) {
		Object *rec = recs[i];
		if (rec == nullptr) {
			continue;
		}
		const Dictionary extra = rec->get(s_extra);
		if (extra.has(key)) {
			out.push_back(recs[i]);
		}
	}
	return out;
}

// The records of `entities` whose prototype is one of a few.
Array ChunkBuildNative::records_of(const Dictionary &entities, const PackedInt32Array &protos) const {
	static const StringName s_proto_id("proto_id");
	Array out;
	const Array recs = entities.values();
	for (int64_t i = 0; i < recs.size(); i++) {
		Object *rec = recs[i];
		if (rec != nullptr && protos.has((int32_t)(int64_t)rec->get(s_proto_id))) {
			out.push_back(recs[i]);
		}
	}
	return out;
}

int64_t ChunkBuildNative::shape_base(Object *rec, bool ore, bool allow_cb, bool allow_col, bool walk_extras) const {
	if (rec == nullptr) {
		return -1;
	}
	const Variant pid_v = rec->get("proto_id");
	const Variant dir_v = rec->get("dir");
	const Variant ex_v = rec->get("extra");
	if (pid_v.get_type() != Variant::INT || dir_v.get_type() != Variant::INT || ex_v.get_type() != Variant::DICTIONARY) {
		return -1;
	}
	bool has_zv;
	int64_t seed;
	return shape_base_of(pid_v, dir_v, ex_v, has_zv, seed, ore, allow_cb, allow_col, walk_extras);
}

int64_t ChunkBuildNative::shape_key(Object *rec, int64_t count, bool ore, bool allow_cb, bool allow_col, bool walk_extras) const {
	if (rec == nullptr) {
		return -1;
	}
	const Variant pid_v = rec->get("proto_id");
	const Variant dir_v = rec->get("dir");
	const Variant ex_v = rec->get("extra");
	if (pid_v.get_type() != Variant::INT || dir_v.get_type() != Variant::INT || ex_v.get_type() != Variant::DICTIONARY) {
		return -1;
	}
	bool has_zv;
	int64_t seed;
	const int64_t base = shape_base_of(pid_v, dir_v, ex_v, has_zv, seed, ore, allow_cb, allow_col, walk_extras);
	return shape_full(base, has_zv, seed, count);
}

namespace {
// The turn Basis(UP, yaw) for a hash's low 16 bits: the table's four values, else made here.
Basis yaw_turn(int64_t h, const PackedFloat32Array &yaws) {
	if (yaws.size() == 65536 * 4) {
		const float *y = yaws.ptr() + (h & 0xffff) * 4;
		return Basis(y[0], 0, y[1], 0, 1, 0, y[2], 0, y[3]);
	}
	return Basis(Vector3(0, 1, 0), (real_t)(double(h & 0xffff) / 65536.0 * Math_TAU));
}

// --tree-shape: chunk_view.gd _model_transform for a tree, float maths as the GDScript's (doubles where GDScript's
// floats are, real_t where a Vector3 / Basis takes them); hash() as GDScript's (Variant::hash). The turn
// Basis(UP, yaw) from `yaws` (chunk_view.gd yaw_table: 4 values a yaw, made by the engine's sin/cos, which ours
// differ from in the last bit now and then); without it (65,536 x 4 values) computed here.
// `tv`: the tree's look as the game has it (nature_looks.gd: its picture, and stamp), -1 when it isn't known.
Transform3D stamp_tree(Transform3D t, int64_t tv) {
	if (tv < 0) {
		return t;
	}
	const real_t code = (real_t)(double(1 | ((tv >> 5) & 0xffff) << 1) / 1073741824.0);
	if (((tv >> 21) & 1) == 1) {
		t.origin.y = code;
	}
	t.basis.rows[1][2] = code;
	return t;
}

Transform3D tree_transform(const Vector2i &fixed, const Vector2 &pos, const Variant &looks, const PackedFloat32Array &yaws, int64_t tv) {
	const Vector3 at(pos.x, 0.0, pos.y);
	const int64_t h = (int64_t)Variant(fixed).hash();
	const double yaw = double(h & 0xffff) / 65536.0 * Math_TAU;
	Basis turn;
	if (yaws.size() == 65536 * 4) {
		const float *y = yaws.ptr() + (h & 0xffff) * 4;
		turn = Basis(y[0], 0, y[1], 0, 1, 0, y[2], 0, y[3]);
	} else {
		turn = Basis(Vector3(0, 1, 0), (real_t)yaw);
	}
	if (looks.get_type() == Variant::ARRAY) {
		const Array ready = looks;
		if (ready.size() >= 2 && ready[0].get_type() == Variant::PACKED_FLOAT32_ARRAY && ready[1].get_type() == Variant::ARRAY) {
			const PackedFloat32Array cum = ready[0];
			const Array shapes = ready[1];
			const Array own = tv >= 0 && ready.size() > 2 ? (Array)ready[2] : Array();
			if (!own.is_empty()) {
				// As its picture shows it, but for a small turn and size of its own (nature_looks.gd OWN_TURN, OWN_SIZE).
				const Array o = own[std::min<int64_t>(tv & 31, own.size() - 1)];
				const int64_t step = ((((h & 0xffff) * 2 * 1456) >> 16) - 1456) & 0xffff;
				const Basis small = yaw_turn(step, yaws);
				const double size = 1.0 - 0.02 + 2.0 * 0.02 * double((h >> 16) & 0xff) / 255.0;
				return stamp_tree(Transform3D((small * (Basis)o[0]) * (real_t)size, at - small.xform((Vector3)o[1])), tv);
			}
			if (!shapes.is_empty()) {
				const double jitter = 0.95 + 0.1 * double((h >> 16) & 0xff) / 255.0;
				const double pick = double((int64_t)Variant(int64_t(h ^ 0x5bd1e995)).hash() & 0xffffff) / 16777216.0;
				// PackedFloat32Array.bsearch(pick) (before: the first not below it), its value a float.
				const float v = (float)pick;
				int64_t lo = 0, hi = cum.size();
				const float *c = cum.ptr();
				while (lo < hi) {
					const int64_t mid = (lo + hi) / 2;
					if (c[mid] < v) {
						lo = mid + 1;
					} else {
						hi = mid;
					}
				}
				if (tv >= 0) {
					lo = tv & 31;
				}
				const int64_t at_i = lo < shapes.size() - 1 ? lo : shapes.size() - 1;
				const Array s = shapes[at_i];
				if (s.size() == 1) {
					const Vector3 sc = (Vector3)s[0] * (real_t)jitter;
					return stamp_tree(Transform3D(turn * Basis::from_scale(sc), at), tv);
				}
				if (s.size() >= 2) {
					const Basis b = (turn * (Basis)s[0]) * (real_t)jitter;
					return stamp_tree(Transform3D(b, at - turn.xform((Vector3)s[1])), tv);
				}
			}
		}
	}
	const double size = 0.9 + 0.2 * double((h >> 16) & 0xff) / 255.0;
	const real_t sz = (real_t)size;
	return stamp_tree(Transform3D(turn * Basis::from_scale(Vector3(sz, sz, sz)), at), tv);
}

// --native-walk-ext: chunk_view.gd _model_transform for an ore tile (resource): its own turn and size from the
// `fixed` hash, taller the richer (`a`, the amount); false when `a` is not a number (GDScript reads it).
bool ore_transform(const Vector2i &fixed, const Vector2 &pos, const Dictionary &extra, const PackedFloat32Array &yaws, Transform3D &out) {
	static const Variant k_a("a");
	double amount = 1000.0;
	if (extra.has(k_a)) {
		const Variant a = extra[k_a];
		if (a.get_type() == Variant::INT) {
			amount = (double)(int64_t)a;
		} else if (a.get_type() == Variant::FLOAT) {
			amount = a;
		} else {
			return false;
		}
	}
	const Vector3 at(pos.x, 0.0, pos.y);
	const int64_t h = (int64_t)Variant(fixed).hash();
	const double size = 0.9 + 0.2 * double((h >> 16) & 0xff) / 255.0;
	double height = size;
	const double am = amount > 1.0 ? amount : 1.0;
	double q = std::log(am) / std::log(10000.0);
	q = q < 0.0 ? 0.0 : (q > 1.0 ? 1.0 : q);
	height *= 0.6 + 0.6 * q;
	out = Transform3D(yaw_turn(h, yaws) * Basis::from_scale(Vector3((real_t)size, (real_t)height, (real_t)size)), at);
	return true;
}

// --native-walk-ext: ModelLibrary.ore_rock_places for a staged ore tile, each rock into `scattered` (rock mesh ->
// per rank, Array of [Transform3D, rec]) as chunk_view.gd _scatter_ore does. `tab` = [rocks, stage counts,
// rocks a stage, sizes a stage, spread]. False (nothing written) when the record's `a` isn't a number or the table is odd.
bool ore_scatter(Object *rec, const Dictionary &extra, const Array &tab, const PackedFloat32Array &yaws, Dictionary &scattered) {
	static const StringName s_pos("pos"), s_fixed("fixed");
	static const Variant k_a("a");
	if (tab.size() < 5 || yaws.size() != 65536 * 4) {
		return false;
	}
	const Variant rocks_v = tab[0], counts_v = tab[1], nr_v = tab[2], sz_v = tab[3], spread_v = tab[4];
	if (rocks_v.get_type() != Variant::ARRAY || counts_v.get_type() != Variant::ARRAY || nr_v.get_type() != Variant::ARRAY
			|| sz_v.get_type() != Variant::ARRAY || spread_v.get_type() != Variant::FLOAT) {
		return false;
	}
	const Array rocks = rocks_v, counts = counts_v, nrocks = nr_v, sizes = sz_v;
	const double spread = spread_v;
	const Variant pos_v = rec->get(s_pos);
	const Variant fixed_v = rec->get(s_fixed);
	if (pos_v.get_type() != Variant::VECTOR2 || fixed_v.get_type() != Variant::VECTOR2I || rocks.is_empty()) {
		return false;
	}
	int64_t amount = 1000;
	if (extra.has(k_a) && !shape_int(extra[k_a], amount)) {
		return false;
	}
	const int n = (int)counts.size();
	if (n < 2 || nrocks.size() < n || sizes.size() < n) {
		return false;
	}
	int stage = 0;
	for (int i = 0; i < n - 1; i++) {
		if (amount >= (int64_t)counts[i]) {
			stage = n - 1 - i;
			break;
		}
	}
	const int64_t count = nrocks[stage];
	const double grow = sizes[stage];
	const Vector2 pos = pos_v;
	const Vector2i fixed = fixed_v;
	const Vector3 at(pos.x, 0.0, pos.y);
	for (int64_t k = 0; k < count; k++) {
		Array ka;
		ka.push_back(fixed);
		ka.push_back(k);
		const int64_t h = (int64_t)Variant(ka).hash();
		const int64_t variant = (h & 0xff) % (int64_t)rocks.size();
		const double dx = (double((h >> 8) & 0x3ff) / 1023.0 * 2.0 - 1.0) * spread;
		const double dz = (double((h >> 18) & 0x3ff) / 1023.0 * 2.0 - 1.0) * spread;
		Array ka2;
		ka2.push_back(fixed);
		ka2.push_back(k);
		ka2.push_back((int64_t)1);
		const int64_t h2 = (int64_t)Variant(ka2).hash();
		const double size = (0.8 + 0.4 * double((h2 >> 16) & 0xff) / 255.0) * grow;
		const real_t sz = (real_t)size;
		const Transform3D xf(yaw_turn(h2, yaws) * Basis::from_scale(Vector3(sz, sz, sz)), at + Vector3((real_t)dx, 0.0, (real_t)dz));
		const Variant rock = rocks[(int)variant];
		if (!scattered.has(rock)) {
			scattered[rock] = Array();
		}
		Array ranks = scattered[rock];
		while ((int64_t)ranks.size() <= k) {
			ranks.push_back(Array());
		}
		Array at_rank = ranks[(int)k];
		Array entry;
		entry.push_back(xf);
		entry.push_back(Variant(rec));
		at_rank.push_back(entry);
	}
	return true;
}
} // namespace

int64_t ChunkBuildNative::walk_ext() const {
	return 1;
}

int64_t ChunkBuildNative::walk_extras() const {
	return 1;
}

Vector3 ChunkBuildNative::stack_tip(const Array &p_surfaces) const {
	double max_y = -std::numeric_limits<double>::infinity();
	bool any = false;
	for (int64_t s = 0; s < p_surfaces.size(); ++s) {
		if (p_surfaces[s].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		PackedVector3Array verts = p_surfaces[s];
		const int64_t n = verts.size();
		if (n <= 0) {
			continue;
		}
		any = true;
		const Vector3 *ptr = verts.ptr();
		for (int64_t i = 0; i < n; ++i) {
			const double y = (double)ptr[i].y;
			if (y > max_y) {
				max_y = y;
			}
		}
	}
	if (!any || max_y <= -1e8) {
		return Vector3(0.0f, -1.0f, 0.0f);
	}
	const double thresh = max_y - 0.14;
	double sum_x = 0.0;
	double sum_z = 0.0;
	int64_t count = 0;
	float seed_x = 0.0f;
	float seed_z = 0.0f;
	bool has_seed = false;
	for (int64_t s = 0; s < p_surfaces.size(); ++s) {
		if (p_surfaces[s].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		PackedVector3Array verts = p_surfaces[s];
		const int64_t n = verts.size();
		const Vector3 *ptr = verts.ptr();
		for (int64_t i = 0; i < n; ++i) {
			const Vector3 &v = ptr[i];
			if ((double)v.y < thresh) {
				continue;
			}
			if (!has_seed) {
				seed_x = v.x;
				seed_z = v.z;
				has_seed = true;
			}
			const double dx = (double)v.x - (double)seed_x;
			const double dz = (double)v.z - (double)seed_z;
			if (std::sqrt(dx * dx + dz * dz) <= 0.65) {
				sum_x += (double)v.x;
				sum_z += (double)v.z;
				count++;
			}
		}
	}
	if (count > 0) {
		return Vector3((real_t)(sum_x / (double)count), (real_t)max_y, (real_t)(sum_z / (double)count));
	}
	return Vector3(0.0f, (real_t)max_y, 0.0f);
}

Transform3D ChunkBuildNative::tree_xform(const Vector2i &fixed, const Vector2 &pos, const Variant &looks, const PackedFloat32Array &yaws, int64_t tv) const {
	return tree_transform(fixed, pos, looks, yaws, tv);
}

PackedFloat32Array ChunkBuildNative::pack_buffer(const Array &xforms, const Array &colors, bool custom, bool upright) const {
	int n = (int)xforms.size();
	PackedFloat32Array out;
	if (n == 0) {
		return out;
	}
	bool with_colors = !colors.is_empty();
	int stride = 12 + (with_colors ? 4 : 0) + (custom ? 4 : 0);
	out.resize((int64_t)n * stride);
	float *w = out.ptrw();
	for (int i = 0; i < n; i++) {
		Transform3D t = xforms[i];
		float *p = w + (int64_t)i * stride;
		if (upright) {
			p[0] = 1.0f;
			p[3] = t.origin.x;
			p[5] = 1.0f;
			p[7] = t.origin.y;
			p[10] = 1.0f;
			p[11] = t.origin.z;
		} else {
			for (int r = 0; r < 3; r++) {
				p[r * 4 + 0] = t.basis.rows[r][0];
				p[r * 4 + 1] = t.basis.rows[r][1];
				p[r * 4 + 2] = t.basis.rows[r][2];
				p[r * 4 + 3] = t.origin[r];
			}
		}
		if (with_colors) {
			Color c = colors[i];
			p[12] = c.r;
			p[13] = c.g;
			p[14] = c.b;
			p[15] = c.a;
		}
	}
	return out;
}

AABB ChunkBuildNative::box_bounds(const AABB &box, const Array &xforms) const {
	int n = (int)xforms.size();
	AABB out;
	Vector3 mn = box.position;
	Vector3 mx = box.position + box.size;
	for (int i = 0; i < n; i++) {
		Transform3D t = xforms[i];
		// Transform3D * AABB (Godot's xform of an AABB).
		Vector3 tmin, tmax;
		for (int r = 0; r < 3; r++) {
			tmin[r] = tmax[r] = t.origin[r];
			for (int c = 0; c < 3; c++) {
				float e = t.basis.rows[r][c] * mn[c];
				float f = t.basis.rows[r][c] * mx[c];
				if (e < f) {
					tmin[r] += e;
					tmax[r] += f;
				} else {
					tmin[r] += f;
					tmax[r] += e;
				}
			}
		}
		AABB b(tmin, tmax - tmin);
		out = (i == 0) ? b : out.merge(b);
	}
	return out;
}

// collect_rows' proto row flags (chunk_view.gd _proto_row).
static const int64_t ROW_SKIP = 1; // no prototype, or hidden: not drawn by the chunk
static const int64_t ROW_SLOW = 2; // cliffs, remnants, staged ores: GDScript
static const int64_t ROW_SWITCHABLE = 4; // Anim.SWITCHABLE_TYPES
static const int64_t ROW_PIPE_GROUND = 8; // pipe-to-ground (an open end has covers drawn)
static const int64_t ROW_DRILL = 16; // mining-drill (wet drills have their own pieces)
static const int64_t ROW_ORE = 32; // --native-walk-ext: a staged ore drawn as scattered rocks (set with ROW_SLOW, so older walks leave it)
static const int64_t SWITCHED_OFF = 5; // Anim.SWITCHED_OFF

namespace {
struct ProtoRow {
	int64_t flags = ROW_SLOW;
	Variant type;
	bool tree = false; // --tree-shape: its type is "tree"
	bool train_stop = false;
	bool turret_painted = false;
	int kind = 0; // --native-walk-ext: 1 a tree, 2 a rock ("simple-entity"), 3 an ore tile ("resource"), else 0
	Array ore; // ROW_ORE: [rocks, stage counts, rocks a stage, sizes a stage, spread] (chunk_view.gd _ore_table)
};

inline bool is_painted_turret_type(const String &ty) {
	return ty == String("ammo-turret") || ty == String("electric-turret")
			|| ty == String("fluid-turret") || ty == String("artillery-turret");
}
// A model's lists on one side, held for the call (the Dictionaries asked once, not per record).
struct MeshSlot {
	Array xs;
	Array rs;
	bool in_by_model = false;
	bool far_known = false;
	Variant far_type;
	Variant far_parts;
	Array far_x;
};

// A shape template's ring (ContactShade.collect, made at the template's origin) moved to the record's place:
// its centre (x, z) and, for a mask's ring, its quad's origin; float maths as the GDScript's Vector2 / Rect2.
Array shape_ring(const Array &g0, const Vector2 &pos) {
	Array g = g0.duplicate();
	if (g.size() >= 2) {
		const real_t cx = (real_t)(double)g0[0] + pos.x;
		const real_t cz = (real_t)(double)g0[1] + pos.y;
		g[0] = (double)cx;
		g[1] = (double)cz;
	}
	if (g.size() >= 9 && g[8].get_type() == Variant::TRANSFORM3D) {
		Transform3D q = g[8];
		q.origin.x += pos.x;
		q.origin.z += pos.y;
		g[8] = q;
	}
	return g;
}

// --walk-shape (collect_rows): the record's row from its shape's template, the record cache filled as
// chunk_view.gd _walk_rec fills it; false (nothing written) when it has none or _walk_rec must see it.
bool shape_row(Object *rec, int64_t pid, int64_t flags, const Dictionary &extra, bool bare, int64_t generation,
		const Dictionary &seen, const Dictionary &shapes, const Dictionary &counts, Array &crow,
		bool extras_ok = false, bool allow_col = false, bool walk_extras = false) {
	static const StringName s_covers("covers"), s_belt_ends("belt_ends"), s_dir("dir"), s_pos("pos"), s_cache_gen("cache_gen"),
			s_cache_mesh("cache_mesh"), s_cache_parts("cache_parts"), s_cache_xform("cache_xform"), s_cache_is_belt("cache_is_belt"),
			s_cache_belt_kind("cache_belt_kind"), s_cache_rings("cache_rings"), s_cache_row("cache_row");
	static const Variant k_cb("cb"), k_fa("fa"), k_pc("pc"), k_col("col");
	if (shapes.is_empty()) {
		return false;
	}
	const bool has_cb_fa = !bare && (extra.has(k_cb) || ((flags & ROW_DRILL) && extra.has(k_fa)));
	if (has_cb_fa && !extras_ok) {
		return false;
	}
	const bool has_col_key = allow_col && !bare && extra.has(k_col);
	bool has_piece_extras = false;
	if ((int64_t)rec->get(s_covers) != 0 || (int64_t)rec->get(s_belt_ends) != 0) {
		if (!extras_ok) {
			return false;
		}
		has_piece_extras = true;
	}
	const Variant dir_v = rec->get(s_dir);
	if (dir_v.get_type() != Variant::INT) {
		return false;
	}
	const int64_t dir = dir_v;
	if (flags & ROW_PIPE_GROUND) {
		const int64_t pc = extra.get(k_pc, 0);
		if ((pc & (int64_t(1) << ((dir >> 2) & 3))) == 0) {
			if (!extras_ok) {
				return false;
			}
			has_piece_extras = true;
		}
	}
	bool has_zv;
	int64_t seed;
	const int64_t base = shape_base_of(pid, dir, extra, has_zv, seed, false, extras_ok, allow_col, walk_extras);
	if (base < 0) {
		return false;
	}
	int64_t count = 0;
	if (has_zv) {
		const Variant c = counts.get(base, Variant());
		if (c.get_type() != Variant::INT) {
			return false;
		}
		count = c;
	}
	const int64_t key = shape_full(base, has_zv, seed, count);
	if (key < 0) {
		return false;
	}
	const Variant t_v = shapes.get(key, Variant());
	if (t_v.get_type() != Variant::ARRAY) {
		return false;
	}
	const Array t = t_v; // [mesh, parts, xform at the origin, is_belt, belt kind, rings at the origin]
	if (t.size() < 6 || t[2].get_type() != Variant::TRANSFORM3D || t[5].get_type() != Variant::ARRAY) {
		return false;
	}
	const Variant mesh_v = t[0];
	if ((Object *)mesh_v == nullptr || !seen.has(mesh_v)) {
		return false;
	}
	const Variant pos_v = rec->get(s_pos);
	if (pos_v.get_type() != Variant::VECTOR2) {
		return false;
	}
	const Vector2 pos = pos_v;
	// ModelLibrary.placed at Vector3(pos.x, 0, pos.y): the origin's y is the template's (0 + offset, then the
	// elevated track), x and z the position plus the template's offset, each one float add as there.
	const Transform3D t0 = t[2];
	const Transform3D xf(t0.basis, Vector3(pos.x + t0.origin.x, t0.origin.y, pos.y + t0.origin.z));
	const Array rings0 = t[5];
	Array rings;
	rings.resize(rings0.size());
	for (int r = 0; r < (int)rings0.size(); r++) {
		const Variant g_v = rings0[r];
		rings[r] = g_v.get_type() == Variant::ARRAY ? Variant(shape_ring(g_v, pos)) : g_v;
	}
	crow.resize(6);
	crow[0] = mesh_v;
	crow[1] = t[1];
	crow[2] = xf;
	crow[3] = t[3];
	crow[4] = t[4];
	crow[5] = rings;
	// --native-walk-extras: records with covers, belt ends or an open underground pipe end (without cb/fa/col)
	// keep their own base row in Rec's cache so later builds hit cache_row directly.
	if (has_cb_fa || has_col_key || (has_piece_extras && !walk_extras)) {
		return true;
	}
	rec->set(s_cache_gen, generation);
	rec->set(s_cache_mesh, mesh_v);
	rec->set(s_cache_parts, t[1]);
	rec->set(s_cache_xform, xf);
	rec->set(s_cache_is_belt, t[3]);
	rec->set(s_cache_belt_kind, t[4]);
	rec->set(s_cache_rings, rings);
	rec->set(s_cache_row, crow);
	return true;
}

// ContactShade constants mirrored for C++ --tree-shape contact ring emission (contact_shade.gd).
static constexpr double CS_MIN_FOOT = 0.12;
static constexpr double CS_MASK_MARGIN = 0.3;
static constexpr double CS_TRUNK_MIN_RADIUS = 0.14;
static constexpr double CS_TRUNK_WORLD_MAX_RADIUS = 0.48;

static Rect2 cs_placed_rect(const Rect2 &r, const Transform3D &xf) {
	const Vector2 cs[4] = {
		r.position,
		Vector2(r.position.x + r.size.x, r.position.y),
		Vector2(r.position.x, r.position.y + r.size.y),
		r.position + r.size
	};
	real_t lox = std::numeric_limits<real_t>::infinity();
	real_t loz = std::numeric_limits<real_t>::infinity();
	real_t hix = -std::numeric_limits<real_t>::infinity();
	real_t hiz = -std::numeric_limits<real_t>::infinity();
	for (int i = 0; i < 4; i++) {
		const Vector3 w = xf.xform(Vector3(cs[i].x, 0.0f, cs[i].y));
		if (w.x < lox) lox = w.x;
		if (w.z < loz) loz = w.z;
		if (w.x > hix) hix = w.x;
		if (w.z > hiz) hiz = w.z;
	}
	return Rect2(lox, loz, hix - lox, hiz - loz);
}

static void cs_add_box_ring(Array &out, Rect2 r, double corner, double rim, double patch, bool joins) {
	const real_t gx = (real_t)std::max(0.0, (CS_MIN_FOOT - (double)r.size.x) * 0.5);
	const real_t gz = (real_t)std::max(0.0, (CS_MIN_FOOT - (double)r.size.y) * 0.5);
	r = r.grow_individual(gx, gz, gx, gz);
	const Vector2 c = r.get_center();
	const double hx = (double)r.size.x * 0.5;
	const double hz = (double)r.size.y * 0.5;
	Array entry;
	entry.resize(8);
	entry[0] = (double)c.x;
	entry[1] = (double)c.y;
	entry[2] = hx;
	entry[3] = hz;
	entry[4] = rim;
	entry[5] = patch;
	entry[6] = std::min(corner, std::min(hx, hz));
	entry[7] = joins;
	out.append(entry);
}

// Emits ContactShade rings from a ContactShade.tree_template() entry at `xf` (exact parity with ContactShade.collect).
static void tree_contact_rings(const Array &tpl, const Transform3D &xf, Array &out) {
	if (tpl.is_empty() || tpl[0].get_type() != Variant::INT) {
		return;
	}
	const int mode = (int)(int64_t)tpl[0];
	if (mode == 1 && tpl.size() >= 6) {
		const real_t mcx = (real_t)(double)tpl[1];
		const real_t mcz = (real_t)(double)tpl[2];
		const double mr = (double)tpl[3];
		const double rim = (double)tpl[4];
		const double patch = (double)tpl[5];
		const Vector3 wc = xf.xform(Vector3(mcx, 0.0f, mcz));
		const Vector3 bx = xf.basis.get_column(0);
		const Vector3 bz = xf.basis.get_column(2);
		const double sx = std::hypot((double)bx.x, (double)bx.z);
		const double sz = std::hypot((double)bz.x, (double)bz.z);
		double sc = 0.5 * (sx + sz);
		if (sc <= 1e-4) {
			sc = 1.0;
		}
		double wr = mr * sc;
		if (wr < CS_TRUNK_MIN_RADIUS) wr = CS_TRUNK_MIN_RADIUS;
		if (wr > CS_TRUNK_WORLD_MAX_RADIUS) wr = CS_TRUNK_WORLD_MAX_RADIUS;
		Array entry;
		entry.resize(8);
		entry[0] = (double)wc.x;
		entry[1] = (double)wc.z;
		entry[2] = wr;
		entry[3] = wr;
		entry[4] = rim;
		entry[5] = patch;
		entry[6] = wr;
		entry[7] = false;
		out.append(entry);
	} else if (mode == 2 && tpl.size() >= 6 && tpl[1].get_type() == Variant::RECT2) {
		const Rect2 region = tpl[1];
		const int64_t slot = tpl[2];
		const double rim = (double)tpl[3];
		const double patch = (double)tpl[4];
		const bool joins = (bool)tpl[5];
		const Vector3 bx = xf.basis.get_column(0);
		const Vector3 bz = xf.basis.get_column(2);
		Basis flat_b;
		flat_b.set_columns(Vector3(bx.x, 0.0f, bx.z), Vector3(0.0f, 1.0f, 0.0f), Vector3(bz.x, 0.0f, bz.z));
		const Transform3D flat(flat_b, Vector3(xf.origin.x, 0.0f, xf.origin.z));
		const Vector2 c = region.get_center();
		const Transform3D quad = flat * Transform3D(Basis::from_scale(Vector3(region.size.x * 0.5f, 1.0f, region.size.y * 0.5f)), Vector3(c.x, 0.0f, c.y));
		const Rect2 inner = cs_placed_rect(region.grow((real_t)-CS_MASK_MARGIN), flat);
		const Vector2 ic = inner.get_center();
		Array entry;
		entry.resize(11);
		entry[0] = (double)ic.x;
		entry[1] = (double)ic.y;
		entry[2] = (double)inner.size.x * 0.5;
		entry[3] = (double)inner.size.y * 0.5;
		entry[4] = rim;
		entry[5] = patch;
		entry[6] = 0.0;
		entry[7] = false;
		entry[8] = quad;
		entry[9] = slot;
		entry[10] = joins;
		out.append(entry);
	} else if (mode == 3 && tpl.size() >= 2 && tpl[1].get_type() == Variant::ARRAY) {
		const Array feet = tpl[1];
		for (int i = 0; i < (int)feet.size(); i++) {
			if (feet[i].get_type() != Variant::ARRAY) {
				continue;
			}
			const Array f = feet[i];
			if (f.size() < 5 || f[0].get_type() != Variant::RECT2) {
				continue;
			}
			const Rect2 r = f[0];
			cs_add_box_ring(out, cs_placed_rect(r, xf), (double)f[1], (double)f[2], (double)f[3], (bool)f[4]);
		}
	} else if (mode == 4 && tpl.size() >= 6 && tpl[1].get_type() == Variant::VECTOR2 && tpl[2].get_type() == Variant::VECTOR2) {
		const Vector2 bmin = tpl[1];
		const Vector2 bmax = tpl[2];
		const Vector2 at(xf.origin.x, xf.origin.z);
		cs_add_box_ring(out, Rect2(at + bmin, bmax - bmin), 0.08, (double)tpl[3], (double)tpl[4], (bool)tpl[5]);
	}
}

// --tree-shape (collect_rows): a tree's row from its shape's tree template ([mesh, parts, NatureLooks' shapes or
// null, ore flag, optional contact template]), its own transform made as _model_transform's, the record cache filled as _walk_rec fills it;
// false (nothing written) when it has none or _walk_rec must see it.
bool tree_row(Object *rec, int64_t pid, int kind, const Dictionary &extra, int64_t generation, const Dictionary &seen,
		const Dictionary &trees, const Dictionary &counts, const PackedFloat32Array &yaws, Array &crow, bool walk_extras = false) {
	static const StringName s_covers("covers"), s_belt_ends("belt_ends"), s_dir("dir"), s_pos("pos"), s_fixed("fixed"),
			s_cache_gen("cache_gen"), s_cache_mesh("cache_mesh"), s_cache_parts("cache_parts"), s_cache_xform("cache_xform"),
			s_cache_is_belt("cache_is_belt"), s_cache_belt_kind("cache_belt_kind"), s_cache_rings("cache_rings"), s_cache_row("cache_row");
	static const Variant k_cb("cb");
	if (trees.is_empty() || extra.has(k_cb)) {
		return false;
	}
	if ((int64_t)rec->get(s_covers) != 0 || (int64_t)rec->get(s_belt_ends) != 0) {
		return false;
	}
	const Variant dir_v = rec->get(s_dir);
	if (dir_v.get_type() != Variant::INT) {
		return false;
	}
	bool has_zv;
	int64_t seed;
	const int64_t base = shape_base_of(pid, (int64_t)dir_v, extra, has_zv, seed, kind == 3, false, false, walk_extras);
	if (base < 0) {
		return false;
	}
	int64_t count = 0;
	if (has_zv) {
		const Variant c = counts.get(base, Variant());
		if (c.get_type() != Variant::INT) {
			return false;
		}
		count = c;
	}
	const int64_t key = shape_full(base, has_zv, seed, count);
	if (key < 0) {
		return false;
	}
	const Variant t_v = trees.get(key, Variant());
	if (t_v.get_type() != Variant::ARRAY) {
		return false;
	}
	const Array t = t_v; // [mesh, parts, looks or null]
	if (t.size() < 3) {
		return false;
	}
	const Variant mesh_v = t[0];
	if ((Object *)mesh_v == nullptr || !seen.has(mesh_v)) {
		return false;
	}
	const Variant pos_v = rec->get(s_pos);
	const Variant fixed_v = rec->get(s_fixed);
	if (pos_v.get_type() != Variant::VECTOR2 || fixed_v.get_type() != Variant::VECTOR2I) {
		return false;
	}
	Transform3D xf;
	if (kind == 3) {
		// an ore tile's template ([mesh, parts, null, 1]): its own turn, size and height from the amount
		if (t.size() < 4 || t[3].get_type() != Variant::INT || (int64_t)t[3] != 1 || !ore_transform(fixed_v, pos_v, extra, yaws, xf)) {
			return false;
		}
	} else {
		if (t.size() >= 4 && t[3].get_type() == Variant::INT && (int64_t)t[3] == 1) {
			return false;
		}
		static const Variant k_tv("tv");
		int64_t tv = -1;
		if (extra.has(k_tv) && !shape_int(extra[k_tv], tv)) {
			return false;
		}
		xf = tree_transform(fixed_v, pos_v, t[2], yaws, tv);
	}
	static const String no_kind("");
	Array rings;
	if (kind != 3 && t.size() >= 5 && t[4].get_type() == Variant::ARRAY) {
		tree_contact_rings(t[4], xf, rings);
	}
	crow.resize(6);
	crow[0] = mesh_v;
	crow[1] = t[1];
	crow[2] = xf;
	crow[3] = false;
	crow[4] = no_kind;
	crow[5] = rings;
	rec->set(s_cache_gen, generation);
	rec->set(s_cache_mesh, mesh_v);
	rec->set(s_cache_parts, t[1]);
	rec->set(s_cache_xform, xf);
	rec->set(s_cache_is_belt, false);
	rec->set(s_cache_belt_kind, no_kind);
	rec->set(s_cache_rings, rings);
	rec->set(s_cache_row, crow);
	return true;
}

// --native-walk-extras helpers for pipe covers and belt ends inside collect_rows.
static constexpr double WALK_TAU = 6.28318530717958647692;
static constexpr int64_t DEFER_CB = 1;
static constexpr int64_t DEFER_FA = 2;
static constexpr int64_t DEFER_COVERS = 4;
static constexpr int64_t DEFER_BELT_ENDS = 8;

inline int64_t walk_safe_int(double v) {
	if (!std::isfinite(v)) {
		return 0;
	}
	const double c = v < -2147483648.0 ? -2147483648.0 : (v > 2147483647.0 ? 2147483647.0 : v);
	return (int64_t)c;
}

inline Basis walk_dir_basis(int64_t dir, const Basis *dir_bases, bool has_dir_bases) {
	if (has_dir_bases && dir >= 0 && dir < 16) {
		return dir_bases[dir];
	}
	const double yaw = -double(dir) / 16.0 * WALK_TAU;
	return Basis(Vector3(0.0f, 1.0f, 0.0f), (real_t)yaw);
}

MeshSlot *get_mesh_slot(HashMap<uint64_t, MeshSlot> &slots_map, Dictionary &by_model, Dictionary &recs_by_model,
		Dictionary &parts_by_model, const Variant &mesh_v, Object *mesh, const Variant &parts_v) {
	const uint64_t mid = mesh->get_instance_id();
	MeshSlot *slot = slots_map.getptr(mid);
	if (slot == nullptr) {
		MeshSlot m;
		slots_map.insert(mid, m);
		slot = slots_map.getptr(mid);
	}
	if (!slot->in_by_model) {
		if (!by_model.has(mesh_v)) {
			by_model[mesh_v] = slot->xs;
			recs_by_model[mesh_v] = slot->rs;
			parts_by_model[mesh_v] = parts_v;
		} else {
			slot->xs = by_model[mesh_v];
			slot->rs = recs_by_model[mesh_v];
		}
		slot->in_by_model = true;
	}
	return slot;
}

struct CapSlot {
	uint64_t mesh_id = 0;
	int64_t pi = 0;
	Array xs;
	Array rs;
};

void append_cap_part(HashMap<uint64_t, CapSlot> &cap_slots_map, Dictionary &cap_parts, const Variant &mesh_v,
		uint64_t mesh_id, int64_t pi, const Variant &part_v, const Transform3D &at, const Array &pair) {
	const uint64_t ckey = (mesh_id * 0x9e3779b97f4a7c15ULL) ^ (uint64_t)(pi + 1);
	CapSlot *cs = cap_slots_map.getptr(ckey);
	if (cs != nullptr && cs->mesh_id == mesh_id && cs->pi == pi) {
		cs->xs.push_back(at);
		cs->rs.push_back(pair);
		return;
	}
	Array key;
	key.resize(2);
	key[0] = mesh_v;
	key[1] = pi;
	Array xs, rs;
	if (!cap_parts.has(key)) {
		Array entry;
		entry.resize(3);
		entry[0] = xs;
		entry[1] = rs;
		entry[2] = part_v;
		cap_parts[key] = entry;
	} else {
		Array entry = cap_parts[key];
		xs = entry[0];
		rs = entry[1];
	}
	xs.push_back(at);
	rs.push_back(pair);
	if (cs == nullptr) {
		CapSlot slot;
		slot.mesh_id = mesh_id;
		slot.pi = pi;
		slot.xs = xs;
		slot.rs = rs;
		cap_slots_map.insert(ckey, slot);
	}
}

struct CoverEntry {
	int state = 0; // 0=none, 1=ready, 2=not_ready
	Variant mesh_v;
	Object *mesh = nullptr;
};

struct BeltEndSub {
	int state = 3; // 0=none, 1=ready, 2=not_ready, 3=unknown
	Variant mesh_v;
	Object *mesh = nullptr;
	Array parts;
	std::vector<bool> part_has_aabb;
	std::vector<AABB> part_aabb;
};

struct BeltEndEntry {
	BeltEndSub sub[2];
};

struct HostPartsEntry {
	std::vector<AABB> aabbs;
};

struct WalkExtrasState {
	bool on = false;
	bool has_dir_bases = false;
	Basis dir_bases[16];
	Transform3D belt_end_facing;
	Dictionary cover_memo;
	Callable cover_resolve;
	Dictionary belt_end_memo;
	Callable belt_end_resolve;
	HashMap<int64_t, CoverEntry> cover_cache;
	HashMap<int64_t, BeltEndEntry> belt_end_cache;
	HashMap<uint64_t, HostPartsEntry> host_parts_cache;
	HashMap<uint64_t, CapSlot> cap_slots[2];
};

void fill_belt_end_sub(BeltEndSub &sub, int state, const Variant &mesh_v, const Variant &parts_v) {
	static const StringName s_mesh("mesh");
	sub.state = state;
	sub.mesh_v = mesh_v;
	sub.mesh = (state == 1) ? (Object *)mesh_v : nullptr;
	if (sub.mesh == nullptr && state == 1) {
		sub.state = 0;
	}
	sub.parts = (sub.state == 1 && parts_v.get_type() == Variant::ARRAY) ? Array(parts_v) : Array();
	sub.part_has_aabb.clear();
	sub.part_aabb.clear();
	if (sub.state == 1 && !sub.parts.is_empty()) {
		const int pn = (int)sub.parts.size();
		sub.part_has_aabb.resize(pn, false);
		sub.part_aabb.resize(pn);
		for (int pi = 0; pi < pn; pi++) {
			const Variant pv = sub.parts[pi];
			if (pv.get_type() != Variant::OBJECT) {
				continue;
			}
			Object *pobj = pv;
			if (pobj == nullptr) {
				continue;
			}
			const Variant pm_v = pobj->get(s_mesh);
			if (pm_v.get_type() != Variant::OBJECT) {
				continue;
			}
			Mesh *pm = Object::cast_to<Mesh>((Object *)pm_v);
			if (pm != nullptr) {
				sub.part_has_aabb[pi] = true;
				sub.part_aabb[pi] = pm->get_aabb();
			}
		}
	}
}

const std::vector<AABB> &get_host_part_aabbs(WalkExtrasState &wx, uint64_t host_mesh_id, const Variant &host_parts_v) {
	static const StringName s_mesh("mesh"), s_lit("lit");
	HostPartsEntry *hp = wx.host_parts_cache.getptr(host_mesh_id);
	if (hp != nullptr) {
		return hp->aabbs;
	}
	HostPartsEntry entry;
	if (host_parts_v.get_type() == Variant::ARRAY) {
		const Array arr = host_parts_v;
		for (int i = 0; i < (int)arr.size(); i++) {
			const Variant ov = arr[i];
			if (ov.get_type() != Variant::OBJECT) {
				continue;
			}
			Object *oobj = ov;
			if (oobj == nullptr || (bool)oobj->get(s_lit)) {
				continue;
			}
			const Variant om_v = oobj->get(s_mesh);
			if (om_v.get_type() != Variant::OBJECT) {
				continue;
			}
			Mesh *om = Object::cast_to<Mesh>((Object *)om_v);
			if (om != nullptr) {
				entry.aabbs.push_back(om->get_aabb());
			}
		}
	}
	wx.host_parts_cache.insert(host_mesh_id, std::move(entry));
	return wx.host_parts_cache.getptr(host_mesh_id)->aabbs;
}

bool emit_covers(WalkExtrasState &wx, Object *rec, int64_t pid, int64_t flags, const Dictionary &extra, bool allow_col,
		const Transform3D &base, int64_t dir, int64_t covers_mask, const Vector2 &pos, const Array &pair,
		HashMap<uint64_t, MeshSlot> &slots_map, Dictionary &by_model, Dictionary &recs_by_model, Dictionary &parts_by_model) {
	static const StringName s_cover_ports("cover_ports");
	// Bits from 32 up are heat joints and buffer stops (building_joins.gd FLUID_MASK): only _add_covers draws them.
	if ((covers_mask >> 32) != 0) {
		return false;
	}
	bool has_zv = false;
	int64_t seed = 0;
	const int64_t sbase = shape_base_of(pid, dir, extra, has_zv, seed, false, true, allow_col, true);
	if (sbase < 0) {
		return false; // extra key (e.g. zmp pack override) may change drawing_pack: defer to _walk_extras
	}
	const int64_t ckey = sbase & ~SHAPE_HAS_ZV;
	CoverEntry *ce = wx.cover_cache.getptr(ckey);
	if (ce == nullptr) {
		CoverEntry resolved_local;
		Variant got = wx.cover_memo.get(ckey, Variant());
		if (got.get_type() == Variant::NIL) {
			got = wx.cover_resolve.call(Variant(rec), pid);
			if (got.get_type() == Variant::BOOL) {
				resolved_local.state = 2; // NOT_READY (not persisted across slices)
			} else if (got.get_type() == Variant::OBJECT && (Object *)got != nullptr) {
				resolved_local.state = 1;
				resolved_local.mesh_v = got;
				resolved_local.mesh = got;
				wx.cover_memo[ckey] = got;
			} else {
				resolved_local.state = 0;
				wx.cover_memo[ckey] = (int64_t)0;
			}
		} else if (got.get_type() == Variant::OBJECT && (Object *)got != nullptr) {
			resolved_local.state = 1;
			resolved_local.mesh_v = got;
			resolved_local.mesh = got;
		} else {
			resolved_local.state = 0;
		}
		wx.cover_cache.insert(ckey, resolved_local);
		ce = wx.cover_cache.getptr(ckey);
	}
	if (ce->state == 2) {
		return false; // piece mesh not ready: defer to _walk_extras
	}
	if (ce->state == 0 || ce->mesh == nullptr) {
		return true; // no cover applies
	}
	MeshSlot *cslot = get_mesh_slot(slots_map, by_model, recs_by_model, parts_by_model, ce->mesh_v, ce->mesh, Array());
	const Transform3D at(walk_dir_basis(dir, wx.dir_bases, wx.has_dir_bases), Vector3(pos.x, base.origin.y, pos.y));
	if (flags & ROW_PIPE_GROUND) {
		const int pdir = 0;
		const double yaw = -double(pdir) / 16.0 * WALK_TAU;
		const Transform3D local(Basis(Vector3(0.0f, 1.0f, 0.0f), (float)yaw), Vector3(0.0f, 0.0f, 0.0f));
		cslot->xs.push_back(at * local);
		cslot->rs.push_back(pair);
		return true;
	}
	const Variant ports_v = rec->get(s_cover_ports);
	if (ports_v.get_type() != Variant::ARRAY) {
		return true;
	}
	const Array ports = ports_v;
	for (int i = 0; i < (int)ports.size(); i++) {
		const Variant pv = ports[i];
		if (pv.get_type() != Variant::ARRAY) {
			continue;
		}
		const Array port = pv;
		if (port.size() < 3 || port[0].get_type() != Variant::VECTOR2) {
			continue;
		}
		const int64_t bit = walk_safe_int((double)port[2]);
		if (bit < 0 || bit >= 31 || (covers_mask & (int64_t(1) << bit)) == 0) {
			continue;
		}
		const Vector2 pat = port[0];
		const int64_t pdir = walk_safe_int((double)port[1]);
		const double yaw = -double(pdir) / 16.0 * WALK_TAU;
		const Transform3D local(Basis(Vector3(0.0f, 1.0f, 0.0f), (float)yaw), Vector3(pat.x, 0.0f, pat.y));
		cslot->xs.push_back(at * local);
		cslot->rs.push_back(pair);
	}
	return true;
}

bool emit_belt_ends(WalkExtrasState &wx, int s, int64_t pid, Object *host_mesh, const Variant &host_parts_v,
		const Transform3D &base, int64_t dir, int64_t belt_ends_mask, const Vector2 &pos, const Array &pair,
		HashMap<uint64_t, MeshSlot> &slots_map, Dictionary &by_model, Dictionary &recs_by_model, Dictionary &parts_by_model,
		Dictionary &cap_parts) {
	const int64_t ax = (int64_t)std::floor((double)pos.x - 0.25);
	const int64_t ay = (int64_t)std::floor((double)pos.y - 0.25);
	const int64_t bx = (int64_t)std::floor((double)pos.x + 0.25);
	const int64_t by = (int64_t)std::floor((double)pos.y + 0.25);
	const int ntiles = (ax == bx && ay == by) ? 1 : 2;
	const int64_t tx[2] = { ax, bx };
	const int64_t ty[2] = { ay, by };
	int64_t need_mask = belt_ends_mask & 3;
	if (ntiles == 2) {
		need_mask |= (belt_ends_mask >> 2) & 3;
	}
	if (need_mask == 0) {
		return true;
	}
	BeltEndEntry *be = wx.belt_end_cache.getptr(pid);
	if (be == nullptr) {
		BeltEndEntry entry;
		const Variant got_v = wx.belt_end_memo.get(pid, Variant());
		if (got_v.get_type() == Variant::ARRAY) {
			const Array got = got_v;
			if (got.size() >= 6) {
				fill_belt_end_sub(entry.sub[0], (int)(int64_t)got[0], got[1], got[2]);
				fill_belt_end_sub(entry.sub[1], (int)(int64_t)got[3], got[4], got[5]);
			}
		}
		wx.belt_end_cache.insert(pid, std::move(entry));
		be = wx.belt_end_cache.getptr(pid);
	}
	const bool miss0 = (need_mask & 1) != 0 && be->sub[0].state == 3;
	const bool miss1 = (need_mask & 2) != 0 && be->sub[1].state == 3;
	if (miss0 || miss1) {
		const Variant got_v = wx.belt_end_resolve.call(pid, need_mask);
		if (got_v.get_type() != Variant::ARRAY) {
			return false;
		}
		const Array got = got_v;
		if (got.size() < 6) {
			return false;
		}
		fill_belt_end_sub(be->sub[0], (int)(int64_t)got[0], got[1], got[2]);
		fill_belt_end_sub(be->sub[1], (int)(int64_t)got[3], got[4], got[5]);
		if (be->sub[0].state != 2 && be->sub[1].state != 2) {
			wx.belt_end_memo[pid] = got;
		}
	}
	if (be->sub[0].state == 2 || be->sub[1].state == 2) {
		return false; // piece mesh not ready: defer to _walk_extras
	}
	const Basis basis = walk_dir_basis(dir, wx.dir_bases, wx.has_dir_bases);
	bool have_inverse = false;
	Transform3D inverse;
	const std::vector<AABB> *host_aabbs = nullptr;
	for (int ti = 0; ti < ntiles; ti++) {
		const int64_t tmask = (belt_ends_mask >> (2 * ti)) & 3;
		if (tmask == 0) {
			continue;
		}
		const Transform3D at = Transform3D(basis, Vector3((real_t)((double)tx[ti] + 0.5), base.origin.y, (real_t)((double)ty[ti] + 0.5))) * wx.belt_end_facing;
		for (int si = 0; si < 2; si++) {
			if ((tmask & (1 << si)) == 0) {
				continue;
			}
			const BeltEndSub &sub = be->sub[si];
			if (sub.state != 1 || sub.mesh == nullptr) {
				continue;
			}
			MeshSlot *pslot = get_mesh_slot(slots_map, by_model, recs_by_model, parts_by_model, sub.mesh_v, sub.mesh, Array());
			pslot->xs.push_back(at);
			pslot->rs.push_back(pair);
			if (!sub.parts.is_empty()) {
				if (!have_inverse) {
					inverse = base.affine_inverse();
					have_inverse = true;
					host_aabbs = &get_host_part_aabbs(wx, host_mesh->get_instance_id(), host_parts_v);
				}
				const Transform3D rel = inverse * at;
				const uint64_t piece_id = sub.mesh->get_instance_id();
				const int pn = (int)sub.parts.size();
				for (int pi = 0; pi < pn; pi++) {
					bool doubled = false;
					if (sub.part_has_aabb[pi] && !host_aabbs->empty()) {
						const AABB box = rel.xform(sub.part_aabb[pi]);
						const Vector3 box_c = box.get_center();
						for (const AABB &theirs : *host_aabbs) {
							if ((double)box_c.distance_to(theirs.get_center()) < 0.05 && (double)box.size.distance_to(theirs.size) < 0.1) {
								doubled = true;
								break;
							}
						}
					}
					if (doubled) {
						continue;
					}
					append_cap_part(wx.cap_slots[s], cap_parts, sub.mesh_v, piece_id, pi, sub.parts[pi], at, pair);
				}
			}
		}
	}
	return true;
}
} // namespace

PackedInt32Array ChunkBuildNative::collect_rows(const Array &recs, int from, int to, const Array &ctx, const Array &keep,
		const Array &merge, const Array &far) const {
	PackedInt32Array slow;
	if (ctx.size() < 6 || keep.size() < 8 || merge.size() < 8 || far.size() < 5) {
		for (int i = from; i < to; i++) {
			slow.push_back(i);
		}
		return slow;
	}
	static const StringName s_cache_gen("cache_gen"), s_cache_row("cache_row"), s_proto_id("proto_id"), s_extra("extra"), s_covers("covers"),
			s_belt_ends("belt_ends"), s_dir("dir"), s_unit("unit"), s_key("key"), s_pos("pos");
	static const Variant k_gh("gh"), k_tg("tg"), k_hid("hid"), k_cb("cb"), k_fa("fa"), k_pc("pc"), k_r("r"), k_g("g"), k_col("col"), k_pack("zmp");
	const int64_t generation = ctx[0];
	const Dictionary working = ctx[1];
	const Dictionary seen = ctx[2];
	Dictionary proto_memo = ctx[3];
	const Callable proto_row = ctx[4];
	const Callable merges_of = ctx[5];
	// --walk-shape: ctx[6] shape key -> template, ctx[7] base key -> variant count, ctx[8] hits (added to).
	const bool shapes_on = ctx.size() >= 9 && ctx[6].get_type() == Variant::DICTIONARY && ctx[7].get_type() == Variant::DICTIONARY;
	const Dictionary shapes = shapes_on ? Dictionary(ctx[6]) : Dictionary();
	const Dictionary shape_counts = shapes_on ? Dictionary(ctx[7]) : Dictionary();
	// --tree-shape: ctx[9] shape key -> tree template, ctx[10] the yaw table.
	const bool trees_on = shapes_on && ctx.size() >= 11 && ctx[9].get_type() == Variant::DICTIONARY
			&& ctx[10].get_type() == Variant::PACKED_FLOAT32_ARRAY && PackedFloat32Array(ctx[10]).size() == 65536 * 4;
	const Dictionary tree_shapes = trees_on ? Dictionary(ctx[9]) : Dictionary();
	const PackedFloat32Array yaws = trees_on ? PackedFloat32Array(ctx[10]) : PackedFloat32Array();
	// --native-walk-ext: ctx[11] the ore rocks' `scattered` Dictionary, ctx[12] the records' pieces to add (an Array
	// of [rec, xform, side] or [rec, xform, side, defer_mask] for _walk_extras); the yaw table ctx[10].
	const bool ext_on = ctx.size() >= 13 && ctx[10].get_type() == Variant::PACKED_FLOAT32_ARRAY && PackedFloat32Array(ctx[10]).size() == 65536 * 4
			&& ctx[11].get_type() == Variant::DICTIONARY && ctx[12].get_type() == Variant::ARRAY;
	const PackedFloat32Array ext_yaws = ext_on ? PackedFloat32Array(ctx[10]) : PackedFloat32Array();
	Dictionary ext_scattered = ext_on ? Dictionary(ctx[11]) : Dictionary();
	Array ext_extras = ext_on ? Array(ctx[12]) : Array();
	const bool use_cache = ctx.size() >= 14 ? bool(ctx[13]) : true;
	const bool whole = ctx.size() >= 15 ? bool(ctx[14]) : true;
	const bool filter_merged = ctx.size() >= 16 ? bool(ctx[15]) : false;
	const bool turret_color = ctx.size() >= 17 ? bool(ctx[16]) : true;
	WalkExtrasState wx;
	if (ext_on && ctx.size() >= 18 && ctx[17].get_type() == Variant::ARRAY) {
		const Array ectx = ctx[17];
		if (ectx.size() >= 6 && ectx[0].get_type() == Variant::ARRAY && ectx[1].get_type() == Variant::TRANSFORM3D
				&& ectx[2].get_type() == Variant::DICTIONARY && ectx[3].get_type() == Variant::CALLABLE
				&& ectx[4].get_type() == Variant::DICTIONARY && ectx[5].get_type() == Variant::CALLABLE) {
			const Array dbs = ectx[0];
			if (dbs.size() == 16) {
				bool ok = true;
				for (int d = 0; d < 16; d++) {
					if (dbs[d].get_type() != Variant::BASIS) {
						ok = false;
						break;
					}
					wx.dir_bases[d] = dbs[d];
				}
				wx.has_dir_bases = ok;
			}
			wx.belt_end_facing = ectx[1];
			set_dict(wx.cover_memo, ectx[2]);
			wx.cover_resolve = ectx[3];
			set_dict(wx.belt_end_memo, ectx[4]);
			wx.belt_end_resolve = ectx[5];
			wx.on = true;
		}
	}
	int64_t shape_hits = 0;
	Array sides[2] = { keep, merge };
	Dictionary by_model[2], recs_by_model[2], parts_by_model[2], switchable[2], belt_kinds[2], painted[2], cap_parts[2];
	bool has_painted[2] = { false, false };
	bool has_cap_parts[2] = { false, false };
	Array rings[2];
	Vector2 lo[2], hi[2];
	for (int s = 0; s < 2; s++) {
		set_dict(by_model[s], sides[s][0]);
		set_dict(recs_by_model[s], sides[s][1]);
		set_dict(parts_by_model[s], sides[s][2]);
		set_dict(switchable[s], sides[s][3]);
		set_dict(belt_kinds[s], sides[s][4]);
		rings[s] = sides[s][5];
		lo[s] = sides[s][6];
		hi[s] = sides[s][7];
		if (sides[s].size() >= 9 && sides[s][8].get_type() == Variant::DICTIONARY) {
			set_dict(painted[s], sides[s][8]);
			has_painted[s] = true;
		}
		if (sides[s].size() >= 10 && sides[s][9].get_type() == Variant::DICTIONARY) {
			set_dict(cap_parts[s], sides[s][9]);
			has_cap_parts[s] = true;
		}
	}
	Dictionary w_off = far[0];
	Dictionary far_xf = far[1];
	Dictionary far_type = far[2];
	Dictionary far_parts = far[3];
	Array far_slow = far[4];
	HashMap<int64_t, ProtoRow> protos;
	HashMap<uint64_t, bool> merges_memo; // mesh id ^ type hash -> FarChunks.merges
	HashMap<uint64_t, MeshSlot> slots[2]; // mesh id -> its lists on that side, looked up once a call
	if (to > (int)recs.size()) {
		to = (int)recs.size();
	}
	for (int i = from; i < to; i++) {
		Object *rec = recs[i];
		if (rec == nullptr) {
			slow.push_back(i);
			continue;
		}
		const Variant pid_v = rec->get(s_proto_id);
		if (pid_v.get_type() != Variant::INT) {
			slow.push_back(i);
			continue;
		}
		const int64_t pid = pid_v;
		ProtoRow *row = protos.getptr(pid);
		if (row == nullptr) {
			ProtoRow r;
			Variant got = proto_memo.get(pid, Variant());
			if (got.get_type() != Variant::ARRAY) {
				got = proto_row.call(pid);
				proto_memo[pid] = got;
			}
			const Array a = got;
			if (a.size() >= 2) {
				r.flags = a[0];
				r.type = a[1];
				r.tree = r.type.get_type() == Variant::STRING && (String)r.type == String("tree");
				r.train_stop = r.type.get_type() == Variant::STRING && (String)r.type == String("train-stop");
				if (r.type.get_type() == Variant::STRING) {
					const String ty = r.type;
					r.turret_painted = is_painted_turret_type(ty);
					r.kind = r.tree ? 1 : (ty == String("simple-entity") ? 2 : (ty == String("resource") ? 3 : 0));
				}
				if ((r.flags & ROW_ORE) && a.size() >= 3 && a[2].get_type() == Variant::ARRAY) {
					r.ore = a[2];
				}
			}
			protos.insert(pid, r);
			row = protos.getptr(pid);
		}
		const int64_t flags = row->flags;
		if (flags & ROW_SKIP) {
			continue;
		}
		const Dictionary extra = rec->get(s_extra);
		const bool bare = extra.is_empty();
		if (!bare && (extra.has(k_gh) || extra.has(k_tg) || extra.has(k_hid))) {
			continue; // ghosts (ghosts.gd), a belt the build of an underground pair mines
		}
		if ((flags & ROW_ORE) && ext_on) {
			// --native-walk-ext: a staged ore tile drawn as scattered rocks (every rock's model known warm)
			if (ore_scatter(rec, extra, row->ore, ext_yaws, ext_scattered)) {
				if (whole) {
					far_slow.push_back(Variant(rec)); // (whole: ModelLibrary's far gather reads such a tile's record)
				}
				shape_hits++;
			} else {
				slow.push_back(i);
			}
			continue;
		}
		if (flags & ROW_SLOW) {
			slow.push_back(i);
			continue;
		}
		if (!use_cache) {
			slow.push_back(i);
			continue;
		}
		const Variant gen_v = rec->get(s_cache_gen);
		Array crow; // [mesh, parts, xform, is_belt, belt kind, rings] (world.gd Rec.cache_row)
		bool have_row = false;
		if (gen_v.get_type() == Variant::INT && (int64_t)gen_v == generation) {
			const Variant row_v = rec->get(s_cache_row);
			if (row_v.get_type() == Variant::ARRAY) {
				crow = row_v;
				have_row = crow.size() >= 6;
			}
		}
		const bool allow_col = ext_on && (row->train_stop || (turret_color && row->turret_painted));
		if (!have_row && shapes_on && gen_v.get_type() == Variant::INT) {
			// --walk-shape: a record not in the record cache whose shape a build resolved already (this
			// generation): its row made from the shape's template, the record cache filled as _walk_rec does.
			have_row = shape_row(rec, pid, flags, extra, bare, generation, seen, shapes, shape_counts, crow, ext_on, allow_col, wx.on);
			if (have_row) {
				shape_hits++;
			}
		}
		if (!have_row && trees_on && (row->tree || (ext_on && row->kind >= 2)) && gen_v.get_type() == Variant::INT) {
			have_row = tree_row(rec, pid, row->kind, extra, generation, seen, tree_shapes, shape_counts, yaws, crow, wx.on);
			if (have_row) {
				shape_hits++;
			}
		}

		if (!have_row) {
			slow.push_back(i);
			continue;
		}
		const Variant mesh_v = crow[0];
		Object *mesh = mesh_v;
		const bool has_cb = !bare && extra.has(k_cb);
		const bool has_fa = !bare && (flags & ROW_DRILL) && extra.has(k_fa);
		if (mesh == nullptr || ((has_cb || has_fa) && !ext_on)) {
			slow.push_back(i);
			continue;
		}
		const Variant col_v = (allow_col && !bare && extra.has(k_col)) ? extra[k_col] : Variant();
		const bool has_col = (col_v.get_type() == Variant::ARRAY && Array(col_v).size() >= 3);
		// Pieces on the record (covers, belt ends, an open underground pipe end, cargo bays, wet drills): its own row as any,
		// the pieces added natively (--native-walk-extras) or by _walk_extras (--native-walk-ext), else left to _walk_rec.
		const int64_t belt_ends_mask = (int64_t)rec->get(s_belt_ends);
		const int64_t covers_mask = (int64_t)rec->get(s_covers);
		const bool with_ends = belt_ends_mask != 0;
		bool under_open = false;
		bool have_dir = false;
		int64_t rec_dir = 0;
		if (flags & ROW_PIPE_GROUND) {
			const Variant dv = rec->get(s_dir);
			if (dv.get_type() == Variant::INT) {
				rec_dir = dv;
				have_dir = true;
			}
			const int64_t pc = extra.get(k_pc, 0);
			if ((pc & (int64_t(1) << ((rec_dir >> 2) & 3))) == 0) {
				under_open = true;
			}
		}
		const bool with_covers = covers_mask != 0 || under_open;
		const bool extras = with_ends || with_covers || has_cb || has_fa;
		if (extras && !ext_on) {
			slow.push_back(i);
			continue;
		}
		const Variant rings_v = crow[5];
		if (rings_v.get_type() != Variant::ARRAY || !seen.has(mesh_v)) {
			slow.push_back(i); // no rings kept, or its pipelines not known warm: PipelineWarm.model_ready
			continue;
		}
		const uint64_t mkey = mesh->get_instance_id() ^ ((uint64_t)row->type.hash() << 1);
		bool *mm = merges_memo.getptr(mkey);
		bool merges;
		if (mm != nullptr) {
			merges = *mm;
		} else {
			merges = merges_of.call(row->type, mesh_v);
			merges_memo.insert(mkey, merges);
		}
		if (!whole && filter_merged && merges) {
			continue;
		}
		const int s = (whole && merges) ? 1 : 0;
		const Variant parts_v = crow[1];
		const Variant xform_v = crow[2];
		if (has_col) {
			if (!has_painted[s]) {
				slow.push_back(i);
				continue;
			}
			const Array col = col_v;
			const Color paint_col(
					float(int64_t(col[0])) / 255.0f,
					float(int64_t(col[1])) / 255.0f,
					float(int64_t(col[2])) / 255.0f,
					1.0f);
			Array paint_key;
			paint_key.resize(2);
			paint_key[0] = mesh_v;
			paint_key[1] = paint_col;
			Array pent;
			if (!painted[s].has(paint_key)) {
				pent.resize(3);
				pent[0] = Array();
				pent[1] = Array();
				pent[2] = parts_v;
				painted[s][paint_key] = pent;
			} else {
				pent = painted[s][paint_key];
			}
			Array pxs = pent[0];
			Array prs = pent[1];
			pxs.push_back(xform_v);
			Array pair;
			pair.resize(2);
			pair[0] = Variant(rec);
			pair[1] = row->type;
			prs.push_back(pair);
			if (whole && s == 1) {
				MeshSlot *slot = slots[s].getptr(mesh->get_instance_id());
				if (slot == nullptr) {
					MeshSlot m;
					if (by_model[s].has(mesh_v)) {
						m.xs = by_model[s][mesh_v];
						m.rs = recs_by_model[s][mesh_v];
						m.in_by_model = true;
					}
					slots[s].insert(mesh->get_instance_id(), m);
					slot = slots[s].getptr(mesh->get_instance_id());
				}
				if (!slot->far_known) {
					slot->far_known = true;
					const Variant t = far_type.get(mesh_v, Variant());
					if (t.get_type() == Variant::NIL) {
						far_type[mesh_v] = row->type;
						far_xf[mesh_v] = slot->far_x;
						far_parts[mesh_v] = parts_v;
						slot->far_type = row->type;
						slot->far_parts = parts_v;
					} else {
						slot->far_type = t;
						slot->far_parts = far_parts[mesh_v];
						slot->far_x = far_xf[mesh_v];
					}
				}
				if (slot->far_type == row->type && slot->far_parts == parts_v) {
					slot->far_x.push_back(xform_v);
				} else {
					far_slow.push_back(Variant(rec));
				}
			}
			continue;
		}
		MeshSlot *slot = get_mesh_slot(slots[s], by_model[s], recs_by_model[s], parts_by_model[s], mesh_v, mesh, parts_v);
		slot->xs.push_back(xform_v);
		Array pair;
		pair.resize(2);
		pair[0] = Variant(rec);
		pair[1] = row->type;
		slot->rs.push_back(pair);
		rings[s].append_array(rings_v);
		if (flags & ROW_SWITCHABLE) {
			const Variant key = rec->get(s_key);
			if (bare || (!extra.has(k_r) && !extra.has(k_g))) {
				const Variant unit = rec->get(s_unit);
				const bool off = (int64_t)working.get(unit, 0) == SWITCHED_OFF;
				if (whole) {
					w_off[unit] = off;
				}
				if (off) {
					switchable[s][key] = true;
				}
			} else {
				switchable[s][key] = true;
			}
		}
		bool have_pos = false;
		Vector2 rec_pos;
		if ((bool)crow[3]) {
			belt_kinds[s][mesh_v] = crow[4];
			rec_pos = rec->get(s_pos);
			have_pos = true;
			lo[s] = lo[s].min(rec_pos);
			hi[s] = hi[s].max(rec_pos);
		}
		if (whole && s == 1 && (with_ends || has_cb)) {
			far_slow.push_back(Variant(rec)); // (cargo pieces and belt ends: far_chunks.gd _gather)
		} else if (whole && s == 1) { // DrawLists.far_note: the far gather reads only what merges
			if (!slot->far_known) {
				slot->far_known = true;
				const Variant t = far_type.get(mesh_v, Variant());
				if (t.get_type() == Variant::NIL) {
					far_type[mesh_v] = row->type;
					far_xf[mesh_v] = slot->far_x;
					far_parts[mesh_v] = parts_v;
					slot->far_type = row->type;
					slot->far_parts = parts_v;
				} else {
					slot->far_type = t;
					slot->far_parts = far_parts[mesh_v];
					slot->far_x = far_xf[mesh_v];
				}
			}
			if (slot->far_type == row->type && slot->far_parts == parts_v) {
				slot->far_x.push_back(xform_v);
			} else {
				far_slow.push_back(Variant(rec));
			}
		}
		if (extras) {
			if (!wx.on) {
				Array e;
				e.push_back(Variant(rec));
				e.push_back(xform_v);
				e.push_back((int64_t)s);
				ext_extras.push_back(e);
			} else {
				int64_t defer_mask = (has_cb ? DEFER_CB : 0) | (has_fa ? DEFER_FA : 0);
				if (with_covers || with_ends) {
					if (xform_v.get_type() != Variant::TRANSFORM3D) {
						defer_mask |= (with_covers ? DEFER_COVERS : 0) | (with_ends ? DEFER_BELT_ENDS : 0);
					} else {
						const Transform3D base_xf = xform_v;
						bool pos_ok = have_pos;
						if (!pos_ok) {
							const Variant pv = rec->get(s_pos);
							if (pv.get_type() == Variant::VECTOR2) {
								rec_pos = pv;
								pos_ok = true;
							}
						}
						bool dir_ok = have_dir;
						if (!dir_ok) {
							const Variant dv = rec->get(s_dir);
							if (dv.get_type() == Variant::INT) {
								rec_dir = dv;
								dir_ok = true;
							}
						}
						if (!pos_ok || !dir_ok) {
							defer_mask |= (with_covers ? DEFER_COVERS : 0) | (with_ends ? DEFER_BELT_ENDS : 0);
						} else {
							if (with_covers) {
								if ((!bare && extra.has(k_pack))
										|| !emit_covers(wx, rec, pid, flags, extra, allow_col, base_xf, rec_dir, covers_mask, rec_pos, pair,
												slots[s], by_model[s], recs_by_model[s], parts_by_model[s])) {
									defer_mask |= DEFER_COVERS;
								}
							}
							if (with_ends) {
								if (!has_cap_parts[s]
										|| !emit_belt_ends(wx, s, pid, mesh, parts_v, base_xf, rec_dir, belt_ends_mask, rec_pos, pair,
												slots[s], by_model[s], recs_by_model[s], parts_by_model[s], cap_parts[s])) {
									defer_mask |= DEFER_BELT_ENDS;
								}
							}
						}
					}
				}
				if (defer_mask != 0) {
					Array e;
					e.push_back(Variant(rec));
					e.push_back(xform_v);
					e.push_back((int64_t)s);
					e.push_back(defer_mask);
					ext_extras.push_back(e);
				}
			}
		}
	}
	for (int s = 0; s < 2; s++) {
		sides[s][6] = lo[s];
		sides[s][7] = hi[s];
	}
	if (shapes_on && shape_hits > 0) {
		Array c = ctx;
		c[8] = (int64_t)c[8] + shape_hits;
	}
	return slow;
}

// ---- ChunkWalkNative (walk-t5): collect_rows' records' pass with most of its work on a job thread. ----

void ChunkWalkNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("snapshot", "recs", "ctx", "from", "to"), &ChunkWalkNative::snapshot);
	ClassDB::bind_method(D_METHOD("run"), &ChunkWalkNative::run);
	ClassDB::bind_method(D_METHOD("has_run"), &ChunkWalkNative::has_run);
	ClassDB::bind_method(D_METHOD("merge", "from", "to", "live", "keep", "merge", "far"), &ChunkWalkNative::merge);
	ClassDB::bind_method(D_METHOD("failed"), &ChunkWalkNative::failed);
	ClassDB::bind_method(D_METHOD("unmark"), &ChunkWalkNative::unmark);
	ClassDB::bind_method(D_METHOD("size"), &ChunkWalkNative::size);
	ClassDB::bind_method(D_METHOD("hits"), &ChunkWalkNative::hits);
}

int ChunkWalkNative::size() const {
	return _cands;
}

int ChunkWalkNative::hits() const {
	return _hits;
}

bool ChunkWalkNative::failed() const {
	return _failed;
}

// Main thread: the records not merged yet that the snapshot marked get their cache_gen back (where still marked),
// as a walk that never marked them leaves it: the walk given up (a slice and the rest walked live).
void ChunkWalkNative::unmark() {
	static const StringName s_cache_gen("cache_gen");
	for (size_t i = _cursor; i < _entries.size(); i++) {
		Entry &e = _entries[i];
		if (e.marked) {
			e.marked = false;
			Object *rec = e.rec;
			const Variant g = rec->get(s_cache_gen);
			if (g.get_type() == Variant::INT && (int64_t)g == SNAP_MARK) {
				rec->set(s_cache_gen, e.orig_gen);
			}
		}
	}
	_cursor = _entries.size();
}

bool ChunkWalkNative::has_run() const {
	return _ran.load(std::memory_order_acquire);
}

// Main thread: what collect_rows reads of each record, in its order of checks (the shape ones left to run()).
int ChunkWalkNative::snapshot(const Array &recs, const Array &ctx, int from, int to) {
	if (from <= 0) { // a new walk; later calls add the records [from, to) (the caller's slices, in order)
		from = 0;
		_entries.clear();
		_cands = 0;
		_hits = 0;
		_cursor = 0;
		_failed = false;
		_merges_memo.clear();
		_ran.store(false, std::memory_order_release);
		_entries.reserve(recs.size());
	}
	const int n = to < 0 || to > (int)recs.size() ? (int)recs.size() : to;
	if (ctx.size() < 6) {
		for (int i = from; i < n; i++) {
			Entry e;
			e.idx = i;
			_entries.push_back(std::move(e));
		}
		return 0;
	}
	static const StringName s_cache_gen("cache_gen"), s_cache_row("cache_row"), s_proto_id("proto_id"), s_extra("extra"), s_covers("covers"),
			s_belt_ends("belt_ends"), s_dir("dir"), s_pos("pos");
	static const Variant k_gh("gh"), k_tg("tg"), k_hid("hid"), k_cb("cb"), k_fa("fa"), k_pc("pc"), k_col("col");
	const int64_t generation = ctx[0];
	_generation = generation;
	Dictionary proto_memo = ctx[3];
	const Callable proto_row = ctx[4];
	const bool shapes_on = ctx.size() >= 8 && ctx[6].get_type() == Variant::DICTIONARY && ctx[7].get_type() == Variant::DICTIONARY;
	set_dict(_shapes, shapes_on ? Dictionary(ctx[6]) : Dictionary());
	set_dict(_counts, shapes_on ? Dictionary(ctx[7]) : Dictionary());
	const bool shapes_any = shapes_on && !_shapes.is_empty();
	HashMap<int64_t, ProtoRow> protos;
	for (int i = from; i < n; i++) {
		Entry e;
		e.idx = i;
		Object *rec = recs[i];
		if (rec == nullptr) {
			_entries.push_back(std::move(e));
			continue;
		}
		const Variant pid_v = rec->get(s_proto_id);
		if (pid_v.get_type() != Variant::INT) {
			_entries.push_back(std::move(e));
			continue;
		}
		const int64_t pid = pid_v;
		ProtoRow *row = protos.getptr(pid);
		if (row == nullptr) {
			ProtoRow r;
			Variant got = proto_memo.get(pid, Variant());
			if (got.get_type() != Variant::ARRAY) {
				got = proto_row.call(pid);
				proto_memo[pid] = got;
			}
			const Array a = got;
			if (a.size() >= 2) {
				r.flags = a[0];
				r.type = a[1];
				r.tree = r.type.get_type() == Variant::STRING && (String)r.type == String("tree");
				r.train_stop = r.type.get_type() == Variant::STRING && (String)r.type == String("train-stop");
				r.turret_painted = r.type.get_type() == Variant::STRING && is_painted_turret_type((String)r.type);
			}
			protos.insert(pid, r);
			row = protos.getptr(pid);
		}
		const int64_t flags = row->flags;
		if (flags & ROW_SKIP) {
			continue;
		}
		const Dictionary extra = rec->get(s_extra);
		const bool bare = extra.is_empty();
		if (!bare && (extra.has(k_gh) || extra.has(k_tg) || extra.has(k_hid))) {
			continue; // ghosts (ghosts.gd), a belt the build of an underground pair mines
		}
		if ((row->train_stop || row->turret_painted) && !bare && extra.has(k_col)) {
			_entries.push_back(std::move(e));
			continue;
		}
		if (flags & ROW_SLOW) {
			_entries.push_back(std::move(e));
			continue;
		}
		const Variant gen_v = rec->get(s_cache_gen);
		bool have_row = false; // (collect_rows: a cached row, else the shape path)
		if (gen_v.get_type() == Variant::INT && (int64_t)gen_v == generation) {
			const Variant row_v = rec->get(s_cache_row);
			if (row_v.get_type() == Variant::ARRAY) {
				const Array crow = row_v;
				if (crow.size() >= 6) {
					have_row = true;
					// collect_rows' checks of a cached row (but its mesh known warm: merge()).
					e.mesh = crow[0];
					Object *mesh = e.mesh;
					bool ok = mesh != nullptr && !(!bare && (extra.has(k_cb) || ((flags & ROW_DRILL) && extra.has(k_fa))))
							&& (int64_t)rec->get(s_covers) == 0 && (int64_t)rec->get(s_belt_ends) == 0;
					if (ok && (flags & ROW_PIPE_GROUND)) {
						const int64_t dir = rec->get(s_dir);
						const int64_t pc = extra.get(k_pc, 0);
						ok = (pc & (int64_t(1) << ((dir >> 2) & 3))) != 0;
					}
					e.rings = crow[5];
					if (ok && e.rings.get_type() == Variant::ARRAY) {
						e.kind = CACHED;
						e.crow = crow;
						e.mesh_id = mesh->get_instance_id();
						e.parts = crow[1];
						e.xform = crow[2];
						e.is_belt_v = crow[3];
						e.kind_v = crow[4];
						e.is_belt = (bool)e.is_belt_v;
						if (e.is_belt) {
							e.pos = rec->get(s_pos);
						}
						e.expect_gen = generation;
					} else {
						e.mesh = Variant();
						e.rings = Variant();
					}
				}
			}
		}
		if (have_row) {
			if (e.kind == SLOW) {
				_entries.push_back(std::move(e));
				continue;
			}
		} else if (shapes_any && gen_v.get_type() == Variant::INT && (int64_t)rec->get(s_covers) == 0 && (int64_t)rec->get(s_belt_ends) == 0) {
			const Variant dir_v = rec->get(s_dir);
			const Variant pos_v = rec->get(s_pos);
			if (dir_v.get_type() == Variant::INT && pos_v.get_type() == Variant::VECTOR2) {
				e.kind = CANDIDATE;
				e.dir = dir_v;
				e.pos = pos_v;
				e.bare = bare;
				if (!bare) {
					set_dict(e.extra, extra.duplicate()); // (main changes a record's extra in place)
				}
				e.expect_gen = SNAP_MARK;
				e.marked = true;
				e.orig_gen = gen_v;
				rec->set(s_cache_gen, SNAP_MARK);
				_cands++;
			}
		}
		if (e.kind != SLOW) {
			e.pid = pid;
			e.flags = flags;
			e.rec = rec;
			e.type = row->type;
		}
		_entries.push_back(std::move(e));
	}
	return _cands;
}

// A job thread: shape_row's checks and the templates, on this store only; new Arrays only (see the header).
void ChunkWalkNative::run() {
	static const Variant k_cb("cb"), k_fa("fa"), k_pc("pc");
	int hits = 0;
	for (Entry &e : _entries) {
		if (e.kind == SLOW) {
			continue;
		}
		if (e.kind == CANDIDATE) {
			e.kind = SLOW; // unless a template is found below
			const Dictionary &extra = e.extra;
			if (!e.bare && (extra.has(k_cb) || ((e.flags & ROW_DRILL) && extra.has(k_fa)))) {
				continue;
			}
			if (e.flags & ROW_PIPE_GROUND) {
				const int64_t pc = extra.get(k_pc, 0);
				if ((pc & (int64_t(1) << ((e.dir >> 2) & 3))) == 0) {
					continue;
				}
			}
			bool has_zv = false;
			int64_t seed = 0;
			const int64_t base = shape_base_of(e.pid, e.dir, extra, has_zv, seed);
			if (base < 0) {
				continue;
			}
			int64_t count = 0;
			if (has_zv) {
				const Variant c = _counts.get(base, Variant());
				if (c.get_type() != Variant::INT) {
					continue;
				}
				count = c;
			}
			const int64_t key = shape_full(base, has_zv, seed, count);
			if (key < 0) {
				continue;
			}
			const Variant t_v = _shapes.get(key, Variant());
			if (t_v.get_type() != Variant::ARRAY) {
				continue;
			}
			const Array t = t_v; // [mesh, parts, xform at the origin, is_belt, belt kind, rings at the origin]
			if (t.size() < 6 || t[2].get_type() != Variant::TRANSFORM3D || t[5].get_type() != Variant::ARRAY) {
				continue;
			}
			const Variant mesh_v = t[0];
			Object *mesh = mesh_v;
			if (mesh == nullptr) {
				continue;
			}
			e.kind = CANDIDATE;
			e.mesh = mesh_v;
			e.mesh_id = mesh->get_instance_id();
			e.parts = t[1];
			e.x0 = t[2];
			e.is_belt_v = t[3];
			e.kind_v = t[4];
			e.is_belt = (bool)e.is_belt_v;
			e.rings0 = t[5];
			// ModelLibrary.placed at the record's place, as shape_row: the template's y, x and z one float add each.
			const Transform3D xf(e.x0.basis, Vector3(e.pos.x + e.x0.origin.x, e.x0.origin.y, e.pos.y + e.x0.origin.z));
			Array rings;
			rings.resize(e.rings0.size());
			for (int r = 0; r < (int)e.rings0.size(); r++) {
				const Variant g_v = e.rings0[r];
				rings[r] = g_v.get_type() == Variant::ARRAY ? Variant(shape_ring(g_v, e.pos)) : g_v;
			}
			e.xform = xf;
			e.rings = rings;
			Array crow;
			crow.resize(6);
			crow[0] = e.mesh;
			crow[1] = e.parts;
			crow[2] = e.xform;
			crow[3] = e.is_belt_v;
			crow[4] = e.kind_v;
			crow[5] = e.rings;
			e.crow = crow;
			hits++;
		}
		Array pair;
		pair.resize(2);
		pair[0] = e.rec;
		pair[1] = e.type;
		e.pair = pair;
	}
	_hits = hits;
	_ran.store(true, std::memory_order_release);
}

// Main thread, after run(): collect_rows' appends for the records with idx in [from, to), in order; those it leaves
// to GDScript back, in order.
PackedInt32Array ChunkWalkNative::merge(int from, int to, const Array &live, const Array &keep, const Array &merge, const Array &far) {
	PackedInt32Array slow;
	if (_failed || !has_run() || live.size() < 3 || keep.size() < 8 || merge.size() < 8 || far.size() < 5) {
		_failed = true;
		unmark();
		return slow;
	}
	static const StringName s_cache_gen("cache_gen"), s_cache_mesh("cache_mesh"), s_cache_parts("cache_parts"), s_cache_xform("cache_xform"),
			s_cache_is_belt("cache_is_belt"), s_cache_belt_kind("cache_belt_kind"), s_cache_rings("cache_rings"), s_cache_row("cache_row"),
			s_key("key"), s_unit("unit"), s_extra("extra");
	static const Variant k_r("r"), k_g("g");
	const Dictionary working = live[0];
	const Dictionary seen = live[1];
	const Callable merges_of = live[2];
	size_t start = _cursor;
	while (start < _entries.size() && _entries[start].idx < from) {
		start++;
	}
	size_t end = start;
	while (end < _entries.size() && _entries[end].idx < to) {
		end++;
	}
	// Any of them changed since the snapshot (world.gd sets a changed record's cache_gen to -1), or a model not
	// known warm (collect_rows' seen check: PipelineWarm.model_ready): nothing written.
	for (size_t i = start; i < end; i++) {
		const Entry &e = _entries[i];
		if (e.kind == SLOW) {
			continue;
		}
		Object *rec = e.rec;
		const Variant g = rec->get(s_cache_gen);
		if (g.get_type() != Variant::INT || (int64_t)g != e.expect_gen || !seen.has(e.mesh)) {
			_failed = true;
			unmark();
			return slow;
		}
	}
	Array sides[2] = { keep, merge };
	Dictionary by_model[2], recs_by_model[2], parts_by_model[2], switchable[2], belt_kinds[2];
	Array rings[2];
	Vector2 lo[2], hi[2];
	for (int s = 0; s < 2; s++) {
		set_dict(by_model[s], sides[s][0]);
		set_dict(recs_by_model[s], sides[s][1]);
		set_dict(parts_by_model[s], sides[s][2]);
		set_dict(switchable[s], sides[s][3]);
		set_dict(belt_kinds[s], sides[s][4]);
		rings[s] = sides[s][5];
		lo[s] = sides[s][6];
		hi[s] = sides[s][7];
	}
	Dictionary w_off = far[0];
	Dictionary far_xf = far[1];
	Dictionary far_type = far[2];
	Dictionary far_parts = far[3];
	Array far_slow = far[4];
	HashMap<uint64_t, MeshSlot> slots[2];
	for (size_t i = start; i < end; i++) {
		Entry &e = _entries[i];
		if (e.kind == SLOW) {
			if (e.marked) { // a shape candidate without a template: its cache_gen back, as collect_rows leaves it
				e.marked = false;
				Object *rec = e.rec;
				const Variant g = rec->get(s_cache_gen);
				if (g.get_type() == Variant::INT && (int64_t)g == SNAP_MARK) {
					rec->set(s_cache_gen, e.orig_gen);
				}
			}
			slow.push_back(e.idx);
			continue;
		}
		e.marked = false;
		const uint64_t mkey = e.mesh_id ^ ((uint64_t)e.type.hash() << 1);
		bool *mm = _merges_memo.getptr(mkey);
		bool merges;
		if (mm != nullptr) {
			merges = *mm;
		} else {
			merges = merges_of.call(e.type, e.mesh);
			_merges_memo.insert(mkey, merges);
		}
		const int s = merges ? 1 : 0;
		MeshSlot *slot = slots[s].getptr(e.mesh_id);
		if (slot == nullptr) {
			MeshSlot m;
			if (!by_model[s].has(e.mesh)) {
				by_model[s][e.mesh] = m.xs;
				recs_by_model[s][e.mesh] = m.rs;
				parts_by_model[s][e.mesh] = e.parts;
			} else {
				m.xs = by_model[s][e.mesh];
				m.rs = recs_by_model[s][e.mesh];
			}
			slots[s].insert(e.mesh_id, m);
			slot = slots[s].getptr(e.mesh_id);
		}
		slot->xs.push_back(e.xform);
		slot->rs.push_back(e.pair);
		rings[s].append_array(e.rings);
		Object *rec = e.rec;
		if (e.flags & ROW_SWITCHABLE) {
			const Variant key = rec->get(s_key);
			const Dictionary extra = rec->get(s_extra);
			if (extra.is_empty() || (!extra.has(k_r) && !extra.has(k_g))) {
				const Variant unit = rec->get(s_unit);
				const bool off = (int64_t)working.get(unit, 0) == SWITCHED_OFF;
				w_off[unit] = off;
				if (off) {
					switchable[s][key] = true;
				}
			} else {
				switchable[s][key] = true;
			}
		}
		if (e.is_belt) {
			belt_kinds[s][e.mesh] = e.kind_v;
			lo[s] = lo[s].min(e.pos);
			hi[s] = hi[s].max(e.pos);
		}
		if (s == 1) { // DrawLists.far_note, as collect_rows
			if (!slot->far_known) {
				slot->far_known = true;
				const Variant t = far_type.get(e.mesh, Variant());
				if (t.get_type() == Variant::NIL) {
					far_type[e.mesh] = e.type;
					far_xf[e.mesh] = slot->far_x;
					far_parts[e.mesh] = e.parts;
					slot->far_type = e.type;
					slot->far_parts = e.parts;
				} else {
					slot->far_type = t;
					slot->far_parts = far_parts[e.mesh];
					slot->far_x = far_xf[e.mesh];
				}
			}
			if (slot->far_type == e.type && slot->far_parts == e.parts) {
				slot->far_x.push_back(e.xform);
			} else {
				far_slow.push_back(e.rec);
			}
		}
		if (e.kind == CANDIDATE) { // the record cache, as shape_row writes it
			rec->set(s_cache_gen, _generation);
			rec->set(s_cache_mesh, e.mesh);
			rec->set(s_cache_parts, e.parts);
			rec->set(s_cache_xform, e.xform);
			rec->set(s_cache_is_belt, e.is_belt_v);
			rec->set(s_cache_belt_kind, e.kind_v);
			rec->set(s_cache_rings, e.rings);
			rec->set(s_cache_row, e.crow);
		}
	}
	for (int s = 0; s < 2; s++) {
		sides[s][6] = lo[s];
		sides[s][7] = hi[s];
	}
	_cursor = end;
	return slow;
}
