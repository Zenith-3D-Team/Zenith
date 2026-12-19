// BeltDrawNative: belt_items.gd's Job (the records' side) in C++. Function for function after
// belt_items.gd and belt_records.gd; each comment there says why. Here only what differs: where GDScript
// rounds to float32 (Vector2/3/4 components, PackedFloat32Array) this casts at the same point, and the
// rest is double, so both paths write identical records.
#include "belt_draw_native.h"

#include "belt_lattice_native.h"
#include "belt_sim_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>

// godot-cpp's master names this Math::PI; its 4.5 branch has the macro.
#ifndef Math_PI
#define Math_PI 3.14159265358979323846
#endif

using namespace godot;

namespace {

typedef BeltDrawNative::i64 i64;

inline i64 now_us() {
	return std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

inline double clampd(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline double lerpd(double a, double b, double t) {
	return a + (b - a) * t;
}

// Math::wrapf
inline double wrapd(double value, double min, double max) {
	double range = max - min;
	return std::fabs(range) < 1e-15 ? min : value - (range * std::floor((value - min) / range));
}

// GDScript's hash(int): Variant::hash() -> hash_one_uint64 (core/templates/hashfuncs.h), a uint32.
// (It had the 64-bit Wang hash, so a model's turn differed from GDScript's; unseen until every item
// turned and tools/belt_draw_diff.py compared the turns.)
inline uint32_t hash_int(i64 x) {
	uint64_t v = (uint64_t)x;
	v = (~v) + (v << 18);
	v = v ^ (v >> 31);
	v = v * 21;
	v = v ^ (v >> 11);
	v = v + (v << 6);
	v = v ^ (v >> 22);
	return (uint32_t)v;
}

inline i64 posmod(i64 a, i64 b) {
	i64 r = a % b;
	if (r != 0 && ((r < 0) != (b < 0))) {
		r += b;
	}
	return r;
}

// Math::round (as roundi)
inline i64 roundi(double x) {
	return (i64)std::round(x);
}

template <class P, class T>
static P to_packed(const std::vector<T> &v) {
	P a;
	a.resize((int64_t)v.size());
	if (!v.empty()) {
		memcpy(a.ptrw(), v.data(), v.size() * sizeof(T));
	}
	return a;
}

} // namespace

// (Records: belt_records_native.cpp.)

// ---------------------------------------------------------------- lanes

BeltDrawNative::BeltDrawNative() {
}

BeltDrawNative::~BeltDrawNative() {
	for (Item *it : items.val_list()) {
		delete it;
	}
	for (Kind *k : kinds.val_list()) {
		delete k;
	}
}

void BeltDrawNative::set_sim(Object *p_sim) {
	sim = Object::cast_to<BeltSimNative>(p_sim);
	sim_ref = Ref<RefCounted>(Object::cast_to<RefCounted>(p_sim));
}

// belt_items.gd _arc
BeltDrawNative::Arc BeltDrawNative::_arc(const int32_t *m) {
	Arc r;
	double ax = (double)m[3], ay = (double)m[4], bx = (double)m[5], by = (double)m[6], cx = (double)m[7], cy = (double)m[8];
	double d = 2.0 * (ax * (by - cy) + bx * (cy - ay) + cx * (ay - by));
	if (std::fabs(d) < 1e-6) {
		return r;
	}
	double a2 = ax * ax + ay * ay;
	double b2 = bx * bx + by * by;
	double c2 = cx * cx + cy * cy;
	double ux = (a2 * (by - cy) + b2 * (cy - ay) + c2 * (ay - by)) / d;
	double uy = (a2 * (cx - bx) + b2 * (ax - cx) + c2 * (bx - ax)) / d;
	double a0 = std::atan2(ay - uy, ax - ux);
	double a1 = std::atan2(cy - uy, cx - ux);
	r.ok = true;
	r.a[0] = ux;
	r.a[1] = uy;
	r.a[2] = (double)Vector2((float)(ax - ux), (float)(ay - uy)).length();
	r.a[3] = a0;
	r.a[4] = wrapd(a1 - a0, -Math_PI, Math_PI);
	return r;
}

void BeltDrawNative::set_lane(i64 key, const PackedInt32Array &meta) {
	if (meta.size() < 9) {
		return;
	}
	Meta mt;
	for (int i = 0; i < 9; i++) {
		mt.m[i] = meta[i];
	}
	auto was = lanes.find(key);
	if (was == lanes.end()) {
		lanes_moved = true;
		if (walk_handover) {
			fresh_lanes.insert(key);
			snapped_lanes.erase(key);
		}
	} else if (memcmp(was->second.m, mt.m, sizeof(mt.m)) != 0) {
		lanes_moved = true;
	}
	lanes[key] = mt;
	if (mt.m[0] == CURVE) {
		Arc a = _arc(mt.m);
		if (a.ok) {
			a.prof = beltcurve::build(a.a[2], a.a[4], (double)mt.m[1], curve_blend);
		}
		arcs[key] = a;
	}
	dropped_meta.erase(key);
	dropped_arcs.erase(key);
}

// (--belt-curve-speed) Every curve's profile again for a new blend (belt_curve_map.h).
void BeltDrawNative::set_curve_blend(double v) {
	if (v == curve_blend) {
		return;
	}
	curve_blend = v;
	for (auto &e : arcs) {
		auto f = lanes.find(e.first);
		if (f != lanes.end() && e.second.ok) {
			e.second.prof = beltcurve::build(e.second.a[2], e.second.a[4], (double)f->second.m[1], curve_blend);
		}
	}
	lanes_moved = true;
}

void BeltDrawNative::drop_lane(i64 key) {
	dropped.insert(key);
	if (walk_handover) {
		fresh_lanes.erase(key);
		snapped_lanes.erase(key);
	}
	auto f = lanes.find(key);
	if (f != lanes.end()) {
		lanes_moved = true;
		dropped_meta[key] = f->second;
		auto a = arcs.find(key);
		if (a != arcs.end()) {
			dropped_arcs[key] = a->second;
		}
	}
	lanes.erase(key);
	arcs.erase(key);
}

Vector4 BeltDrawNative::_point(i64 key, double pos) const {
	auto f = lanes.find(key);
	if (f == lanes.end()) {
		return Vector4(0.0f, (float)height, 0.0f, 0.0f);
	}
	const Arc *arc = nullptr;
	if (f->second.m[0] == CURVE) {
		auto ar = arcs.find(key);
		if (ar != arcs.end()) {
			arc = &ar->second;
		}
	}
	return _point_m(f->second.m, arc, pos, height);
}

Vector4 BeltDrawNative::_point_m(const int32_t *m, const Arc *arc, double pos, double height) {
	double fr = clampd(pos / (double)std::max(m[1], 1), 0.0, 1.0);
	double x, y;
	if (m[0] == CURVE && arc != nullptr && arc->ok) {
		const double *a = arc->a;
		double u = fr;
		double r = a[2];
		if (arc->prof.on) {
			beltcurve::at(arc->prof, fr, u, r);
		}
		double ang = a[3] + a[4] * u;
		x = a[0] + std::cos(ang) * r;
		y = a[1] + std::sin(ang) * r;
	} else {
		x = lerpd((double)m[3], (double)m[7], fr);
		y = lerpd((double)m[4], (double)m[8], fr);
	}
	return Vector4((float)(x / 256.0), (float)height, (float)(y / 256.0), m[0] == UG_HIDDEN ? 0.0f : 1.0f);
}

Vector2i BeltDrawNative::_advance(i64 key, i64 pos, i64 d) {
	i64 k = key;
	i64 p = pos;
	i64 left = d;
	int guard = 0;
	while (left > p && guard < 4096) {
		left -= p;
		i64 nx = sim->next_of(k);
		auto f = (nx == 0) ? lanes.end() : lanes.find(nx);
		if (nx == 0 || f == lanes.end()) {
			return Vector2i((int32_t)k, 0);
		}
		k = nx;
		p = f->second.m[1];
		guard++;
	}
	return Vector2i((int32_t)k, (int32_t)(p - left));
}

bool BeltDrawNative::_straight_kind(i64 key) const {
	auto f = lanes.find(key);
	return f != lanes.end() && f->second.m[0] != CURVE && f->second.m[0] != UG_HIDDEN;
}

Vector2 BeltDrawNative::_dir(i64 key) const {
	auto f = lanes.find(key);
	if (f == lanes.end()) {
		return Vector2();
	}
	const int32_t *m = f->second.m;
	return Vector2((float)(m[3] - m[7]), (float)(m[4] - m[8])).normalized();
}

// belt_paths.gd path_at, then belt_items.gd _at
Vector3 BeltDrawNative::_at(const Item *it, double t) const {
	double g = it->t_to <= it->t_from ? 1.0 : clampd((t - it->t_from) / (it->t_to - it->t_from), 0.0, 1.0);
	if (it->path.empty()) {
		return it->from + it->step * (float)g;
	}
	int pieces = (int)(it->path.size() / 4) - 1;
	double f = clampd(g, 0.0, 1.0) * pieces;
	int i = std::min((int)f, pieces - 1);
	double u = f - i;
	int a = i * 4;
	const float *p = it->path.data();
	Vector4 o((float)lerpd(p[a], p[a + 4], u), (float)lerpd(p[a + 1], p[a + 5], u), (float)lerpd(p[a + 2], p[a + 6], u),
			(float)lerpd(p[a + 3], p[a + 7], u));
	return it->from + Vector3(o.x, o.y, o.z);
}

// item_cards.gd yaw_for (turn_for(seed) for a lone item or a pile's bottom)
double BeltDrawNative::_yaw_for(i64 seed) {
	return ((double)posmod((i64)hash_int(seed), 2001) / 1000.0 - 1.0) * beltn::item_max_yaw;
}

// ---------------------------------------------------------------- view

bool BeltDrawNative::_set_view() {
	if (!view_cull || view_all) {
		return false;
	}
	double keep = tight_cull ? clampd((double)std::max(view.size.x, view.size.y) * 0.15, 2.0, 8.0) : (double)VIEW_KEEP;
	if (planned_any && planned_view.encloses(view)) {
		if (!tight_cull) {
			return false;
		}
		if ((double)planned_view.size.x <= (double)view.size.x + 2.0 * keep + 6.0
				&& (double)planned_view.size.y <= (double)view.size.y + 2.0 * keep + 6.0) {
			return false;
		}
	}
	planned_view = view.grow((float)keep);
	planned_any = true;
	return true;
}

bool BeltDrawNative::_in_view(i64 key, i64 pos, i64 reach) const {
	if (!view_cull || view_all) {
		return true;
	}
	Vector4 p = _point(key, (double)pos);
	Rect2 r = planned_view.grow((float)(VIEW_MARGIN + (double)std::max<i64>(reach, 0) / 256.0));
	return r.has_point(Vector2(p.x, p.z));
}

// (lattice) Whether a motion from line position `pos` of lane `key` over `reach` stays on lanes the lattice
// draws (belt_items.gd _on_lat).
bool BeltDrawNative::_on_lat(i64 key, i64 pos, i64 reach) const {
	auto f = lat_ahead.find(key);
	return f != lat_ahead.end() && std::max<i64>(reach, 0) <= pos + f->second;
}

// Why an item's motion isn't drawn: 0 it is, 1 out of the planned view, 2 (park_lat) on the lattice's lanes
// all along, so its mask hides it there anyway.
int BeltDrawNative::_hide_why(i64 key, i64 pos, i64 reach, i64 v) const {
	if (!_in_view(key, pos, reach)) {
		return 1;
	}
	if (park_lat && !lat_ahead.empty() && _on_lat(key, pos, v > 0 ? reach : 0)) {
		return 2;
	}
	return 0;
}

void BeltDrawNative::_set_lat(Item *it, bool on) {
	if (it->lat == on) {
		return;
	}
	it->lat = on;
	if (on) {
		lat_items.set(it, true);
	} else {
		lat_items.erase(it);
	}
}

// (later_tick) Something _apply_early reads of the item may have changed: its waiting changes are tried again.
void BeltDrawNative::_touch(Item *it) {
	it->ver = ++ver_seq;
	if (it->waits) {
		retry.push_back(it->uid);
	}
}

void BeltDrawNative::_park(Item *it) {
	if (it->slot >= 0) {
		// (dump_parks, belt_items.gd's) Its record hidden: the draw dump says so, as gone.
		if (dumping && dump_parks) {
			dump_gone.push_back(it->uid);
		}
		_unplace(it);
	}
	it->parked = true;
	it->renew = -1.0;
	renewing.erase(it);
	it->path.clear();
	_mark(it);
	_touch(it);
}

void BeltDrawNative::_unpark(Item *it) {
	it->parked = false;
	_set_lat(it, false);
	_place(it);
	i64 n = it->count;
	it->count = 1;
	_set_count(it, n);
	_touch(it);
}

void BeltDrawNative::_replan_parked() {
	i64 now = (i64)std::floor(fold_tick);
	for (Item *it : items.val_list()) {
		if (!it->parked) {
			if (tight_cull && it->slot >= 0 && !kept.has(it) && it->hide_at < 0.0 && it->show_at < 0.0) {
				i64 d = (it->v > 0 && now > it->t0) ? std::min<i64>(it->v * (now - it->t0), it->reach) : 0;
				Vector2i at = d > 0 ? _advance(it->lane, it->pos, d) : Vector2i((int32_t)it->lane, (int32_t)it->pos);
				int why = _hide_why(at.x, at.y, it->reach - d, it->v);
				if (why != 0) {
					_park(it);
					_set_lat(it, why == 2);
					parked++;
				}
			}
			continue;
		}
		i64 d = (it->v > 0 && now > it->t0) ? std::min<i64>(it->v * (now - it->t0), it->reach) : 0;
		Vector2i at = d > 0 ? _advance(it->lane, it->pos, d) : Vector2i((int32_t)it->lane, (int32_t)it->pos);
		int why = _hide_why(at.x, at.y, it->reach - d, it->v);
		if (why != 0) {
			_set_lat(it, why == 2);
			continue;
		}
		if (d > 0) {
			it->lane = at.x;
			it->pos = at.y;
			it->reach -= d;
			auto f = lanes.find(it->lane);
			it->run = (f != lanes.end() && f->second.m[0] == STRAIGHT) ? it->pos + sim->run_of(it->lane) : 0;
			it->t0 = now;
		}
		if (model_cap < 0 && it->key < 0) {
			it->key = it->item_id;
		}
		if (lod_split && it->key >= 0) {
			Vector4 p_up = _point(it->lane, (double)it->pos);
			_set_unpark_key(it, Vector3(p_up.x, p_up.y, p_up.z));
		}
		_unpark(it);
		_plan(it);
		unparked++;
	}
}

// ---------------------------------------------------------------- the lattice's lanes

// The lattice's update (run before this job) added and removed lanes: how far lattice lanes go on past each
// worked out again; (ask view) lanes leaving it whose checks failed in places alone asked for now; (park_lat)
// items no longer on its lanes all along planned again from their motion as _replan_parked does (an item on
// a lane dropped from the square stands where it is, for the far icons' hand-over), and placed items now on
// them all along let go of their slots. `graph`: the lanes' links may have moved (every lane looked at).
void BeltDrawNative::_relattice(const PackedInt64Array &add, const PackedInt64Array &del, bool graph) {
	for (int64_t q = 0; q < del.size(); q++) {
		lat.erase(del[q]);
	}
	for (int64_t q = 0; q < add.size(); q++) {
		lat.insert(add[q]);
	}
	bool changed = add.size() > 0 || del.size() > 0;
	if (!changed && !(graph && !lat.empty())) {
		return;
	}
	lat_ahead_dirty = true;  // (worked out when parking or the counters need it)
	for (int64_t q = 0; q < del.size(); q++) {
		i64 k = del[q];
		if (lat_pend.erase(k) > 0 && !lat.count(k) && lanes.count(k) && !dropped.count(k)) {
			asked[k] = now_msec;
			resend.push_back(k);
			ask_lat++;
		}
	}
	// Standing items at pos < 4 on closed lattice lanes sit on the exit boundary outside _mark()'s
	// lo = 4.0 mask: mark them dirty when their lane enters or leaves lat so their record toggles immediately.
	if (add.size() > 0 || del.size() > 0) {
		std::unordered_set<i64> touched;
		touched.reserve((size_t)(add.size() + del.size()));
		for (int64_t q = 0; q < add.size(); q++) {
			touched.insert(add[q]);
		}
		for (int64_t q = 0; q < del.size(); q++) {
			touched.insert(del[q]);
		}
		for (Item *it_t : items.val_list()) {
			if (!it_t->parked && it_t->v == 0 && it_t->pos < 4 && touched.count(it_t->lane) > 0) {
				_mark(it_t);
			}
		}
	}
	if (!park_lat) {
		return;
	}
	_lat_ahead();
	i64 now = (i64)std::floor(fold_tick);
	if (del.size() > 0 || graph) {
		std::vector<Item *> list = lat_items.key_list();
		for (Item *it : list) {
			if (dropped.count(it->lane) || dropped_meta.count(it->lane)) {
				_stand_dropped(it, now);
				continue;
			}
			i64 d = (it->v > 0 && now > it->t0) ? std::min<i64>(it->v * (now - it->t0), it->reach) : 0;
			Vector2i at = d > 0 ? _advance(it->lane, it->pos, d) : Vector2i((int32_t)it->lane, (int32_t)it->pos);
			int why = _hide_why(at.x, at.y, it->reach - d, it->v);
			if (why == 2) {
				continue;
			}
			_set_lat(it, false);
			if (why == 1) {
				continue;  // (out of view: parked as anything out of it is)
			}
			if (d > 0) {
				it->lane = at.x;
				it->pos = at.y;
				it->reach -= d;
				auto f = lanes.find(it->lane);
				it->run = (f != lanes.end() && f->second.m[0] == STRAIGHT) ? it->pos + sim->run_of(it->lane) : 0;
				it->t0 = now;
			}
			_unpark(it);
			_plan(it);
			lat_unparks++;
		}
	}
	if (add.size() > 0 || graph) {
		std::vector<Item *> cand;
		for (Kind *kind : kinds.val_list()) {
			for (const SlotRef &e : kind->slots) {
				if (e.it != nullptr && e.k == 0 && !e.it->parked && lat.count(e.it->lane)) {
					cand.push_back(e.it);
				}
			}
		}
		for (Item *it : cand) {
			i64 d = (it->v > 0 && now > it->t0) ? std::min<i64>(it->v * (now - it->t0), it->reach) : 0;
			Vector2i at = d > 0 ? _advance(it->lane, it->pos, d) : Vector2i((int32_t)it->lane, (int32_t)it->pos);
			if (!_on_lat(at.x, at.y, it->v > 0 ? it->reach - d : 0)) {
				continue;
			}
			_park(it);
			_set_lat(it, true);
			lat_parks++;
		}
	}
}

// For each lane the lattice draws, how far (1/256) lattice lanes go on past its exit: its next's length and
// that one's own, to the first lane that isn't the lattice's (a ring of them: LAT_FAR).
void BeltDrawNative::_lat_ahead() {
	lat_ahead_dirty = false;
	lat_ahead.clear();
	std::vector<i64> path;
	std::unordered_map<i64, size_t> on_path;
	for (i64 start : lat) {
		if (lat_ahead.count(start)) {
			continue;
		}
		path.clear();
		on_path.clear();
		i64 k = start;
		i64 tail = 0;
		size_t last = 0;
		bool none = false;
		while (true) {
			on_path[k] = path.size();
			path.push_back(k);
			i64 nx = sim->next_of(k);
			auto nf = nx == 0 ? lanes.end() : lanes.find(nx);
			if (nx == 0 || nf == lanes.end() || !lat.count(nx)) {
				last = path.size() - 1;
				tail = 0;
				break;
			}
			auto af = lat_ahead.find(nx);
			if (af != lat_ahead.end()) {
				last = path.size() - 1;
				tail = std::min<i64>(LAT_FAR, (i64)nf->second.m[1] + af->second);
				break;
			}
			auto pf = on_path.find(nx);
			if (pf != on_path.end()) {
				for (size_t j = pf->second; j < path.size(); j++) {
					lat_ahead[path[j]] = LAT_FAR;
				}
				none = pf->second == 0;
				last = none ? 0 : pf->second - 1;
				tail = LAT_FAR;
				break;
			}
			k = nx;
		}
		if (none) {
			continue;
		}
		lat_ahead[path[last]] = tail;
		for (size_t j = last; j-- > 0;) {
			i64 nxt = path[j + 1];
			auto nf = lanes.find(nxt);
			i64 len = nf == lanes.end() ? 0 : (i64)nf->second.m[1];
			lat_ahead[path[j]] = std::min<i64>(LAT_FAR, len + lat_ahead[nxt]);
		}
	}
}

// (park_lat) An item parked on the lattice's lanes whose lane was dropped from the square in this job's
// messages: placed standing where its motion has it now (the dropped lanes' meta as they were), so its going
// keeps it for the far icons (_go) and the belt is never bare; out of view it stays parked (it just goes).
bool BeltDrawNative::_stand_dropped(Item *it, i64 now) {
	_set_lat(it, false);
	i64 d = (it->v > 0 && now > it->t0) ? std::min<i64>(it->v * (now - it->t0), it->reach) : 0;
	auto meta_of = [this](i64 key) -> const Meta * {
		auto f = lanes.find(key);
		if (f != lanes.end()) {
			return &f->second;
		}
		auto g = dropped_meta.find(key);
		return g == dropped_meta.end() ? nullptr : &g->second;
	};
	i64 k = it->lane;
	i64 p = it->pos;
	i64 left = d;
	bool stuck = false;
	int guard = 0;
	while (left > p && guard < 4096) {
		left -= p;
		i64 nx = sim->next_of(k);
		const Meta *nm = nx == 0 ? nullptr : meta_of(nx);
		if (nm == nullptr) {
			stuck = true;
			break;
		}
		k = nx;
		p = nm->m[1];
		guard++;
	}
	const Meta *m = meta_of(k);
	if (m == nullptr) {
		return false;
	}
	const Arc *arc = nullptr;
	auto a = arcs.find(k);
	if (a != arcs.end()) {
		arc = &a->second;
	} else {
		auto b = dropped_arcs.find(k);
		if (b != dropped_arcs.end()) {
			arc = &b->second;
		}
	}
	Vector4 q = _point_m(m->m, arc, (double)(stuck ? 0 : p - left), height);
	if (view_cull && !view_all && !planned_view.grow((float)VIEW_MARGIN).has_point(Vector2(q.x, q.z))) {
		return false;
	}
	_set_unpark_key(it, Vector3(q.x, q.y, q.z));
	_unpark(it);
	it->v = 0;
	it->from = Vector3(q.x, q.y, q.z);
	it->step = Vector3();
	it->path.clear();
	it->t_from = fold_tick;
	it->t_to = fold_tick;
	it->hidden = q.w < 0.5f;
	it->renew = -1.0;
	renewing.erase(it);
	_mark(it);
	lat_unparks++;
	return true;
}

// ---------------------------------------------------------------- changes

void BeltDrawNative::_apply_changes(const Dictionary &ch) {
	if (!ch_applied_lanes.empty()) {
		ch_applied_lanes.clear();
	}
	PackedInt64Array uids = ch["uid"];
	puts.clear();
	put_show.clear();
	if (ch.has("hand_why")) {
		PackedInt32Array hw = ch["hand_why"];
		PackedInt64Array hu = ch["hand_uid"];
		PackedInt64Array ht = ch["hand_tick"];
		PackedInt64Array hi = ch.has("hand_ins") ? (PackedInt64Array)ch["hand_ins"] : PackedInt64Array();
		for (int64_t j = 0; j < hw.size(); j++) {
			if (hw[j] == 3) {
				i64 uid = hu[j];
				i64 pt = ht[j];
				puts[uid] = pt;
				i64 st = pt;
				if (drop_glide && (j >= hi.size() || hi[j] == 0)) {
					auto hf = drop_handoffs.find(uid);
					if (hf != drop_handoffs.end()) {
						st = hf->second;
					}
				}
				put_show[uid] = st;
			}
		}
	}
	changes = uids.size();
	PackedInt32Array itemsa = ch["item"];
	PackedInt32Array stacks = ch["stack"];
	PackedInt64Array keys = ch["key"];
	PackedInt32Array poss = ch["pos"];
	PackedInt64Array ticks = ch["tick"];
	PackedInt32Array speeds = ch["speed"];
	PackedInt32Array reaches = ch["reach"];
	PackedInt32Array runs = ch["run"];
	PackedInt64Array gone = ch["gone"];
	PackedInt64Array gone_ticks = ch.has("gone_tick") ? (PackedInt64Array)ch["gone_tick"] : PackedInt64Array();
	PackedInt32Array gone_at = ch.has("gone_at") ? (PackedInt32Array)ch["gone_at"] : PackedInt32Array();
	// (--belt-verify-keep) Why each went: 1 the game said so (a take), 0 the simulation's own (a read, a run-off).
	PackedInt32Array gone_why = ch.has("gone_why") ? (PackedInt32Array)ch["gone_why"] : PackedInt32Array();
	gone_n = gone.size();
	if (turn_id && ch.has("num")) {
		// (turn_id) The simulation's number for each item changed (belt_items.gd).
		PackedInt64Array nums = ch["num"];
		for (int64_t i = 0; i < nums.size() && i < uids.size(); i++) {
			if (nums[i] >= 0) {
				nums_of[uids[i]] = nums[i];
			}
		}
	}
	// (take_changes() fills the lists in lockstep; a shorter one, from any other caller of run_job,
	// is never read past its end.)
	i64 n_ch = uids.size();
	for (i64 n : { (i64)itemsa.size(), (i64)stacks.size(), (i64)keys.size(), (i64)poss.size(), (i64)ticks.size(),
				 (i64)speeds.size(), (i64)reaches.size(), (i64)runs.size() }) {
		n_ch = std::min(n_ch, n);
	}
	changes = n_ch;
	const i64 *U = uids.ptr();
	const int32_t *I = itemsa.ptr();
	const int32_t *S = stacks.ptr();
	const i64 *K = keys.ptr();
	const int32_t *P = poss.ptr();
	const i64 *T = ticks.ptr();
	const int32_t *V = speeds.ptr();
	const int32_t *R = reaches.ptr();
	const int32_t *RN = runs.ptr();
	i64 now = (i64)std::floor(fold_tick);
	if (!_cut_resume_tick.empty()) {
		_cut_resume_tick.clear();
	}
	if (cut_guard && early && early_stop) {
		for (i64 i = 0; i < n_ch; i++) {
			if (V[i] > 0 && T[i] > now) {
				auto cr = _cut_resume_tick.find(U[i]);
				if (cr == _cut_resume_tick.end() || T[i] > cr->second) {
					_cut_resume_tick[U[i]] = T[i];
				}
			}
		}
	}
	std::unordered_set<i64> held;
	std::vector<i64> idx;
	if (coalesce) {
		last_i.clear();
		last_i.reserve((size_t)n_ch);
		for (i64 i = 0; i < n_ch; i++) {
			if (T[i] > now) {
				idx.push_back(i);
			} else {
				last_i[U[i]] = i;
			}
		}
		if (cut_guard && !idx.empty() && !last_i.empty()) {
			size_t w_idx = 0;
			for (size_t r_idx = 0; r_idx < idx.size(); r_idx++) {
				i64 ii = idx[r_idx];
				auto li = last_i.find(U[ii]);
				if (li != last_i.end() && ii < li->second) {
					continue;
				}
				idx[w_idx++] = ii;
			}
			idx.resize(w_idx);
		}
		coalesced = n_ch - (i64)idx.size() - (i64)last_i.size();
		for (auto &kv : last_i) {
			idx.push_back(kv.second);
		}
		std::sort(idx.begin(), idx.end());
	}
	if (later_tick) {
		_drain_due(now);
	} else if (!later.empty()) {
		std::vector<Later> lt;
		lt.swap(later);
		for (const Later &e : lt) {
			if (e.tick > now || held.count(e.uid)) {
				if (early && e.what == 0 && !held.count(e.uid)) {
					early_tries++;
					if (_apply_early(e.uid, e.item, e.stack, e.key, e.pos, e.tick, e.speed, e.reach, e.run, now)) {
						continue;
					}
				}
				held.insert(e.uid);
				later.push_back(e);
			} else if (e.what == 0) {
				_apply_one(e.uid, e.item, e.stack, e.key, e.pos, e.tick, e.speed, e.reach, e.run);
			} else {
				_go(e.uid, (int)e.item);
			}
		}
	}
	i64 gi = 0;
	i64 ng = gone.size();
	bool timed = gone_order && gone_ticks.size() == ng && gone_at.size() == ng;
	const i64 *G = gone.ptr();
	const i64 *GT = gone_ticks.ptr();
	const int32_t *GA = gone_at.ptr();
	bool has_why = gone_why.size() == ng;
	i64 n_walk = coalesce ? (i64)idx.size() : n_ch;
	for (i64 w = 0; w < n_walk; w++) {
		i64 i = coalesce ? idx[(size_t)w] : w;
		while (timed && gi < ng && GA[gi] <= i) {
			_go_or_hold(G[gi], GT[gi], now, held, has_why ? gone_why[gi] : 0);
			gi++;
		}
		i64 uid = U[i];
		bool h = _held(uid, held);
		if (cut_guard && h && T[i] <= now) {
			_purge_waiting(uid, &held);
			h = false;
		}
		if (T[i] > now || h) {
			bool tried = false;
			i64 rt = INT64_MAX;
			if (early && !h) {
				early_tries++;
				tried = true;
				if (_apply_early(uid, I[i], S[i], K[i], P[i], T[i], V[i], R[i], RN[i], now, &rt)) {
					continue;
				}
			}
			_hold(Later{ 0, uid, T[i], I[i], S[i], K[i], P[i], V[i], R[i], RN[i] }, held, tried, rt);
			continue;
		}
		_apply_one(uid, I[i], S[i], K[i], P[i], T[i], V[i], R[i], RN[i]);
	}
	while (gi < ng) {
		_go_or_hold(G[gi], timed ? GT[gi] : now, now, held, has_why ? gone_why[gi] : 0);
		gi++;
	}
	if (!later_tick) {
		later_n = (i64)later.size();
	}
	_ask_mismatches(ch);
}

// Whether changes of the item wait (taken after them, in order).
bool BeltDrawNative::_held(i64 uid, const std::unordered_set<i64> &held) const {
	if (later_tick) {
		return !waiting.empty() && waiting.count(uid) != 0;
	}
	return !held.empty() && held.count(uid) != 0;
}

// A change (or a going) to wait for the next jobs: in the list, or (later_tick) behind the item's others,
// its first filed by tick (`tried`: it was just tried early and wasn't taken; retry_at: a start, tried again
// once the drawn tick reaches the item's t0).
void BeltDrawNative::_hold(const Later &e, std::unordered_set<i64> &held, bool tried, i64 retry_at) {
	if (!later_tick) {
		held.insert(e.uid);
		later.push_back(e);
		return;
	}
	later_n++;
	Waiting &w = waiting[e.uid];
	bool first = w.head >= w.q.size();
	w.q.push_back(e);
	if (!first) {
		return;
	}
	Item **pit = items.get(e.uid);
	Item *it = pit == nullptr ? nullptr : *pit;
	if (it != nullptr) {
		it->waits = true;
	}
	w.tried = tried ? (it != nullptr ? it->ver : -1) : -2;
	w.retry_at = tried ? retry_at : INT64_MAX;
	_file(e.uid, w);
}

// (later_tick) Files the item under the tick its first waiting change takes effect at (or is tried again).
void BeltDrawNative::_file(i64 uid, Waiting &w) {
	if (w.head >= w.q.size()) {
		return;
	}
	i64 t = std::min(w.q[w.head].tick, w.retry_at);
	if (t != w.filed) {
		due[t].push_back(uid);
		w.filed = t;
	}
}

// (later_tick) The waiting changes this job can take: those of the items filed up to the drawn tick and of
// the items that changed since their first was tried; of every waiting item when the lanes' links may have
// moved (a lane set or dropped, a relink since the last job or one pending: an early take walks the lanes
// ahead). Anything else would be tried as it was last time and stay. Same takes as the list's, item by item.
void BeltDrawNative::_drain_due(i64 now) {
	std::vector<i64> work;
	while (!due.empty() && due.begin()->first <= now) {
		i64 tb = due.begin()->first;
		std::vector<i64> &v = due.begin()->second;
		for (i64 uid : v) {
			auto wf = waiting.find(uid);
			if (wf != waiting.end() && wf->second.filed == tb) {
				wf->second.filed = INT64_MIN;
			}
		}
		work.insert(work.end(), v.begin(), v.end());
		due.erase(due.begin());
	}
	bool all = graph_now && early;
	if (all) {
		work.clear();
		work.reserve(waiting.size());
		for (auto &kv : waiting) {
			work.push_back(kv.first);
		}
	} else {
		work.insert(work.end(), retry.begin(), retry.end());
	}
	// (By uid, as belt_items.gd: the order hands out slots, so both twins compact a kind in the same job.)
	std::sort(work.begin(), work.end());
	work.erase(std::unique(work.begin(), work.end()), work.end());
	retry.clear();
	i64 lv = sim->get_links_ver();
	for (i64 uid : work) {
		_drain(uid, now, all);
	}
	drained += (i64)work.size();
	if (early && !all && sim->get_links_ver() != lv) {
		// (Links worked out again on the way: every first change tried again, with them.)
		work.clear();
		for (auto &kv : waiting) {
			work.push_back(kv.first);
		}
		std::sort(work.begin(), work.end());
		for (i64 uid : work) {
			_drain(uid, now, true);
		}
		drained += (i64)work.size();
	}
}

// (later_tick) One item's waiting changes, in order: those due taken, then the first tried early (when
// anything it reads may have changed since its last try), until one stays.
void BeltDrawNative::_drain(i64 uid, i64 now, bool all) {
	auto wf = waiting.find(uid);
	if (wf == waiting.end()) {
		return;
	}
	Waiting &w = wf->second;
	while (w.head < w.q.size()) {
		const Later e = w.q[w.head];
		if (e.tick <= now) {
			w.head++;
			later_n--;
			w.tried = -2;
			w.retry_at = INT64_MAX;
			if (e.what == 0) {
				_apply_one(e.uid, e.item, e.stack, e.key, e.pos, e.tick, e.speed, e.reach, e.run);
			} else {
				_go(e.uid, (int)e.item);
			}
			continue;
		}
		if (early && e.what == 0) {
			Item **pit = items.get(uid);
			Item *it = pit == nullptr ? nullptr : *pit;
			if (it == nullptr) {
				w.tried = -1;
			} else if (all || it->ver != w.tried || now >= w.retry_at) {
				early_tries++;
				i64 rt = INT64_MAX;
				if (_apply_early(e.uid, e.item, e.stack, e.key, e.pos, e.tick, e.speed, e.reach, e.run, now, &rt)) {
					w.head++;
					later_n--;
					w.tried = -2;
					w.retry_at = INT64_MAX;
					continue;
				}
				w.tried = it->ver;
				w.retry_at = rt;
			}
		}
		break;
	}
	if (w.head >= w.q.size()) {
		Item **pit = items.get(uid);
		if (pit != nullptr) {
			(*pit)->waits = false;
		}
		waiting.erase(wf);
		return;
	}
	if (w.head >= 32 && w.head * 2 >= w.q.size()) {
		w.q.erase(w.q.begin(), w.q.begin() + (std::ptrdiff_t)w.head);
		w.head = 0;
	}
	if (w.retry_at <= now) {
		w.retry_at = INT64_MAX;  // (not tried, no item: nothing to try again for)
	}
	_file(uid, w);
}

// The lanes whose drift check failed, asked for again (`bre`), each at most every ASK_AGAIN_MSEC, as before;
// (--belt-sim-ask=view) a lane the lattice draws only when its count is wrong (every 30 s at most: places
// and ids drifting on a full lane are what the lattice ignores; asked the moment it leaves the lattice), one
// out of the planned view every 12 s, doubling to 60 s while it keeps failing. (ask_near) Nearest the view's
// middle first: the bridge reads them in the order asked, bre_cap an update.
void BeltDrawNative::_ask_mismatches(const Dictionary &ch) {
	PackedInt64Array mism = ch["mismatch"];
	PackedInt32Array mn = ch.has("mismatch_n") ? (PackedInt32Array)ch["mismatch_n"] : PackedInt32Array();
	if (mism.size() == 0) {
		return;
	}
	Vector2 c = view_all ? Vector2(square.x, square.y) : view.get_center();
	std::vector<std::pair<double, i64>> out;
	bool far_on = sim != nullptr && sim->window_on();
	for (i64 i = 0; i < mism.size(); i++) {
		i64 key = mism[i];
		int mval = i < mn.size() ? mn[i] : 1;
		bool count = mval != 0;
		bool sim_empty = anti_blink && mval == 2;
		auto lf = lanes.find(key);
		int cls = 0;  // 0 in view, 1 the lattice's, 2 out of view, 3 (far_on) outside the draw window
		bool in_lat = lat.count(key) > 0;
		if (far_on && sim->lane_window(key) == 0) {
			cls = 3;
		} else if (in_lat) {
			cls = 1;
		} else if (sim_no_bre && ((sim != nullptr && sim->is_lane_packed_one_kind(key)) || sim_packed_param.count(key) > 0)) {
			cls = 1;
		} else if (lf != lanes.end() && !_in_view(key, lf->second.m[1] / 2, 0)) {
			cls = 2;
		}
		i64 every = cls == 3 ? ASK_FAR_MSEC : ASK_AGAIN_MSEC;
		bool starving_split = ask_starving_splitters && sim != nullptr && cls != 3
				&& sim->is_split_out_or_next(key) && (mval == 2 || sim->is_lane_empty(key));
		if (!starving_split && lat_no_bre && cls == 1 && !sim_empty) {
			if (in_lat) {
				lat_pend.insert(key);
			}
			ask_held++;
			continue;
		}
		if (ask_mode == 1) {
			if (cls == 1) {
				if (!sim_empty && !starving_split) {
					if (!count) {
						if (in_lat) {
							lat_pend.insert(key);
						}
						ask_held++;
						continue;
					}
					every = ASK_LATTICE_MSEC;
				}
			} else if (cls == 2) {
				auto of = out_every.find(key);
				every = of == out_every.end() ? ASK_OUT_MSEC : of->second;
			} else {
				out_every.erase(key);
			}
		}
		auto f = asked.find(key);
		i64 last = f == asked.end() ? -LAT_FAR : f->second;
		if (far_on && cls != 3 && !far_asked.empty() && far_asked.erase(key) > 0) {
			last = -LAT_FAR;  // (W5b: asked while far, now in the window: at once)
		}
		if (now_msec - last < (starving_split ? ASK_STARVE_MSEC : every)) {
			ask_held++;
			if (cls == 3) {
				ask_far_held++;
			}
			continue;
		}
		asked[key] = now_msec;
		if (cls == 3) {
			far_asked.insert(key);
		}
		if (ask_mode == 1 && cls == 2) {
			// (Failing again after a quiet spell: from 12 s again.)
			auto of = out_every.find(key);
			bool fresh = of == out_every.end() || now_msec - last > 2 * every;
			out_every[key] = fresh ? ASK_OUT_MSEC : std::min<i64>(every * 2, ASK_OUT_MAX_MSEC);
		}
		if (cls == 1) {
			lat_pend.erase(key);
			ask_lat++;
		} else if (cls == 2) {
			ask_out++;
		} else if (cls == 3) {
			ask_far++;
		} else {
			ask_view++;
		}
		double d2 = 0.0;
		if (lf != lanes.end()) {
			Vector4 p = _point(key, (double)lf->second.m[1] * 0.5);
			double dx = (double)p.x - (double)c.x;
			double dz = (double)p.z - (double)c.y;
			d2 = dx * dx + dz * dz;
		}
		out.push_back(std::make_pair(d2, key));
	}
	if (ask_near) {
		std::sort(out.begin(), out.end());
	}
	for (const auto &e : out) {
		resend.push_back(e.second);
	}
}

void BeltDrawNative::_purge_waiting(i64 uid, std::unordered_set<i64> *held) {
	if (later_tick) {
		auto wf = waiting.find(uid);
		if (wf != waiting.end()) {
			later_n -= (i64)(wf->second.q.size() - wf->second.head);
			waiting.erase(wf);
		}
		Item **pit = items.get(uid);
		if (pit != nullptr) {
			(*pit)->waits = false;
		}
	} else {
		if (held != nullptr) {
			held->erase(uid);
		}
		if (!later.empty()) {
			later.erase(std::remove_if(later.begin(), later.end(),
					[uid](const Later &e) { return e.uid == uid; }), later.end());
			later_n = (i64)later.size();
		}
	}
}

void BeltDrawNative::_go_or_hold(i64 uid, i64 t, i64 now, std::unordered_set<i64> &held, int why) {
	Item **pit = items.get(uid);
	if (removed_now && (brm_gone.count(uid) || (pit != nullptr && rm_set.count((*pit)->lane)))) {
		_purge_waiting(uid, &held);
		_go(uid, 1);
		return;
	}
	if (t > now && !dropped.empty()) {
		if (pit != nullptr && dropped.count((*pit)->lane)) {
			t = now;
		}
	}
	if (t > now || _held(uid, held)) {
		_hold(Later{ 1, uid, t, (i64)why, 0, 0, 0, 0, 0, 0 }, held, false, INT64_MAX);
		return;
	}
	_go(uid, why);
}

// `why` (--belt-verify-keep): 1 the game confirmed it went (a take, its belt removed), 0 the simulation's own.
void BeltDrawNative::_go(i64 uid, int why) {
	Item **pit = items.get(uid);
	if (pit == nullptr) {
		return;
	}
	Item *it = *pit;
	if (it->vkeep) {
		// (Kept unconfirmed and gone again: now it goes.)
		vkept.erase(it);
		it->vkeep = false;
		_remove(uid);
		return;
	}
	if (it->parked) {
		_remove(uid);
		return;
	}
	Vector3 at = _at(it, fold_tick);
	Vector3 sq = square;
	bool outside = sq.z >= 0.0f && (std::fabs((double)at.x - (double)sq.x) > (double)sq.z || std::fabs((double)at.z - (double)sq.y) > (double)sq.z);
	if (keep_on && why == 0 && keep_ticks > 0 && !outside && !it->hidden && it->hide_at < 0.0 && it->show_at <= fold_tick
			&& !kept.has(it) && !dropped.count(it->lane) && !lat.count(it->lane)
			&& !(removed_now && (brm_gone.count(uid) || rm_set.count(it->lane)))) {
		// (--belt-verify-keep) Gone unconfirmed while drawn: drawn on along its record (moving with its lane) and
		// hidden keep_ticks on by its record's hide tick, unless it comes back (_apply_one) or the game confirms.
		it->vkeep = true;
		it->hide_at = fold_tick + (double)keep_ticks;
		vkept.set(it, true);
		keeps++;
		_mark(it);
		return;
	}
	if (drop_square && dropped.count(it->lane) && sq.z > 2.0f) {
		// (drop_square) A lane gone inside the loaded square: no far icon covers the spot, the item goes.
		const Meta *dm = nullptr;
		auto fl = lanes.find(it->lane);
		if (fl != lanes.end()) {
			dm = &fl->second;
		} else {
			auto fd = dropped_meta.find(it->lane);
			if (fd != dropped_meta.end()) {
				dm = &fd->second;
			}
		}
		if (dm != nullptr && std::fabs((double)dm->m[3] / 256.0 - (double)sq.x) < (double)sq.z - 2.0 && std::fabs((double)dm->m[4] / 256.0 - (double)sq.y) < (double)sq.z - 2.0) {
			_remove(uid);
			return;
		}
	}
	bool keep_far = removed_now ? outside : (dropped.count(it->lane) || outside);
	if (keep_far && !(removed_now && (brm_gone.count(uid) || rm_set.count(it->lane))) && far_given) {
		int cx = (int)std::floor((double)at.x / 32.0);
		int cz = (int)std::floor((double)at.z / 32.0);
		if (far_hold || !far_built.count(_chunk_key(cx, cz))) {
			it->kept_at = now_msec;
			it->v = 0;
			it->from = at;
			it->step = Vector3();
			it->path.clear();
			it->t_from = fold_tick;
			it->t_to = fold_tick;
			it->renew = -1.0;
			renewing.erase(it);
			kept.set(it, Vector2i(cx, cz));
			_mark(it);
			_touch(it);
			return;
		}
	}
	_remove(uid);
}

void BeltDrawNative::_brm_cleanup() {
	if (!removed_now || rm_set.empty()) {
		return;
	}
	struct Tile {
		int x, z;
	};
	std::vector<Tile> rm_tiles;
	std::unordered_set<i64> rm_tile_keys;
	for (i64 key : rm_set) {
		auto lf = lanes.find(key);
		if (lf == lanes.end()) {
			continue;
		}
		const int32_t *m = lf->second.m;
		double mx = (double)(m[3] + m[7]) / 512.0;
		double mz = (double)(m[4] + m[8]) / 512.0;
		double cx = (double)m[5] / 256.0;
		double cz = (double)m[6] / 256.0;
		for (auto [px, pz] : { std::make_pair(mx, mz), std::make_pair(cx, cz) }) {
			int tx = (int)std::floor(px);
			int tz = (int)std::floor(pz);
			i64 tk = _chunk_key(tx, tz);
			if (rm_tile_keys.insert(tk).second) {
				rm_tiles.push_back(Tile{ tx, tz });
			}
		}
	}
	auto in_rm_tile = [&](double x, double z) -> bool {
		int tx = (int)std::floor(x);
		int tz = (int)std::floor(z);
		if (!rm_tile_keys.count(_chunk_key(tx, tz))) {
			return false;
		}
		return x > (double)tx + 0.002 && x < (double)tx + 0.998 && z > (double)tz + 0.002 && z < (double)tz + 0.998;
	};
	auto clip_seg = [&](double p0x, double p0z, double p1x, double p1z) -> double {
		double dx = p1x - p0x;
		double dz = p1z - p0z;
		double best = 2.0;
		for (const Tile &t : rm_tiles) {
			double x0 = (double)t.x + 0.002;
			double x1 = (double)t.x + 0.998;
			double z0 = (double)t.z + 0.002;
			double z1 = (double)t.z + 0.998;
			double tmin = 0.0;
			double tmax = 1.0;
			if (std::fabs(dx) < 1e-9) {
				if (p0x < x0 || p0x > x1) {
					continue;
				}
			} else {
				double a = (x0 - p0x) / dx;
				double b = (x1 - p0x) / dx;
				if (a > b) {
					std::swap(a, b);
				}
				tmin = std::max(tmin, a);
				tmax = std::min(tmax, b);
				if (tmin > tmax) {
					continue;
				}
			}
			if (std::fabs(dz) < 1e-9) {
				if (p0z < z0 || p0z > z1) {
					continue;
				}
			} else {
				double a = (z0 - p0z) / dz;
				double b = (z1 - p0z) / dz;
				if (a > b) {
					std::swap(a, b);
				}
				tmin = std::max(tmin, a);
				tmax = std::min(tmax, b);
				if (tmin > tmax) {
					continue;
				}
			}
			if (tmin >= 0.0 && tmin <= 1.0) {
				best = std::min(best, tmin);
			}
		}
		return best;
	};
	std::vector<i64> uids = items.key_list();
	for (i64 uid : uids) {
		Item **pit = items.get(uid);
		if (pit == nullptr) {
			continue;
		}
		Item *it = *pit;
		if (rm_set.count(it->lane)) {
			_purge_waiting(uid);
			_remove(uid);
			continue;
		}
		if (it->parked || kept.has(it) || rm_tiles.empty()) {
			continue;
		}
		Vector3 at = _at(it, fold_tick);
		if (in_rm_tile((double)at.x, (double)at.z)) {
			_purge_waiting(uid);
			_remove(uid);
			continue;
		}
		if (it->t_to <= fold_tick) {
			continue;
		}
		if (it->path.empty()) {
			if (it->step == Vector3()) {
				continue;
			}
			double g0 = it->t_to <= it->t_from ? 0.0 : clampd((fold_tick - it->t_from) / (it->t_to - it->t_from), 0.0, 1.0);
			Vector3 p0 = it->from + it->step * (float)g0;
			Vector3 p1 = it->from + it->step;
			double s = clip_seg((double)p0.x, (double)p0.z, (double)p1.x, (double)p1.z);
			if (s <= 1.0) {
				double g_hit = g0 + s * (1.0 - g0);
				double t_hit = it->t_from + (it->t_to - it->t_from) * g_hit;
				if (g_hit <= 0.0001 || t_hit <= fold_tick) {
					it->from = at;
					it->step = Vector3();
					it->t_from = fold_tick;
					it->t_to = fold_tick;
				} else {
					it->step = it->step * (float)g_hit;
					it->t_to = t_hit;
				}
				it->renew = -1.0;
				renewing.erase(it);
				_mark(it);
				_touch(it);
			}
		} else {
			int n_pts = (int)(it->path.size() / 4);
			if (n_pts < 2) {
				continue;
			}
			double g0 = it->t_to <= it->t_from ? 0.0 : clampd((fold_tick - it->t_from) / (it->t_to - it->t_from), 0.0, 1.0);
			for (int j = 0; j < n_pts - 1; j++) {
				double sg1 = (double)(j + 1) / (double)(n_pts - 1);
				if (sg1 <= g0) {
					continue;
				}
				double sg0 = std::max(g0, (double)j / (double)(n_pts - 1));
				Vector3 q0 = _at(it, it->t_from + (it->t_to - it->t_from) * sg0);
				Vector3 q1 = _at(it, it->t_from + (it->t_to - it->t_from) * sg1);
				double s = clip_seg((double)q0.x, (double)q0.z, (double)q1.x, (double)q1.z);
				if (s <= 1.0) {
					double g_hit = sg0 + s * (sg1 - sg0);
					Vector3 p_hit = q0 + (q1 - q0) * (float)s;
					double t_hit = it->t_from + (it->t_to - it->t_from) * g_hit;
					it->from = at;
					if (g_hit <= g0 + 0.0001 || t_hit <= fold_tick) {
						it->step = Vector3();
						it->t_to = fold_tick;
					} else {
						it->step = p_hit - at;
						it->t_to = t_hit;
					}
					it->t_from = fold_tick;
					it->path.clear();
					pathed.erase(it);
					_free_path(it);
					it->renew = -1.0;
					renewing.erase(it);
					_mark(it);
					_touch(it);
					break;
				}
			}
		}
	}
}

// belt_items.gd's _apply_early: a change after the drawn tick taken now when nothing shows early (a start
// of a standing item, or a continuation of a moving item's record across a line's end). Not taken only for
// want of time (a start whose item stands there from a later tick): `retry_at` says that tick.
bool BeltDrawNative::_apply_early(i64 uid, i64 item, i64 stack, i64 key, i64 pos, i64 t0, i64 v, i64 reach, i64 run, i64 now,
		i64 *retry_at) {
	Item **pit = items.get(uid);
	if (pit == nullptr) {
		// (--inserter-handoff / --belt-drop-glide / --belt-walk-handover) An item a hand or Z-drop puts on its belt,
		// or an item on a newly-loaded lane while walk_handover is on: made now, hidden till put tick or shown at now.
		auto pf = puts.find(uid);
		bool is_put = pf != puts.end() && pf->second == t0;
		bool is_walk_new = walk_handover && fresh_lanes.count(key) > 0;
		if (!is_put && !is_walk_new) {
			return false;
		}
		_apply_one(uid, item, stack, key, pos, t0, v, reach, run);
		Item **nit = items.get(uid);
		if (nit != nullptr) {
			double st = (double)now;
			if (is_put) {
				auto sf = put_show.find(uid);
				st = sf != put_show.end() ? (double)sf->second : (double)t0;
			}
			if (cut_guard) {
				(*nit)->show_at = st > fold_tick ? st : -1.0;
				if ((*nit)->hide_at >= 0.0 && (*nit)->show_at >= 0.0 && (*nit)->hide_at <= (*nit)->show_at) {
					(*nit)->hide_at = -1.0;
				}
			} else {
				(*nit)->show_at = st;
			}
			_mark(*nit);
		}
		early_n++;
		return true;
	}
	Item *it = *pit;
	i64 n = std::max<i64>(1, std::min<i64>(stack, MAX_STACK));
	if (walk_handover && kept.has(it) && fresh_lanes.count(key) > 0 && !it->vkeep) {
		kept.erase(it);
		_apply_one(uid, item, stack, key, pos, t0, v, reach, run);
		Item **nit = items.get(uid);
		if (nit != nullptr) {
			(*nit)->show_at = (double)now;
			_mark(*nit);
		}
		early_n++;
		return true;
	}
	if (it->parked || it->item_id != item || (i64)it->count != n || kept.has(it) || it->vkeep) {
		return false;
	}
	if (ease_on && it->ease_end > fold_tick) {
		return false;  // (--belt-verify-ease: easing; taken on its tick, eased again from where it is drawn)
	}
	if (it->v <= 0) {
		if (v > 0 && it->lane == key && it->pos == pos) {
			if (it->t0 <= now) {
				_apply_one(uid, item, stack, key, pos, t0, v, reach, run);
				early_n++;
				return true;
			}
			if (retry_at != nullptr) {
				*retry_at = it->t0;
			}
		}
		return false;
	}
	if (v != it->v) {
		if (v == 0 && early_stop) {
			_cut_at_stop(it, key, pos, t0, now);
		}
		return false;
	}
	i64 d = it->v * (t0 - it->t0);
	if (d <= 0) {
		return false;
	}
	Vector2i at = _advance(it->lane, it->pos, d);
	if ((i64)at.x != key || (i64)at.y != pos) {
		return false;
	}
	i64 d0 = std::max<i64>(0, std::min<i64>(it->v * (now - it->t0), d));
	Vector2i from = _advance(it->lane, it->pos, d0);
	it->lane = from.x;
	it->pos = from.y;
	it->t0 = d0 > 0 ? std::max<i64>(it->t0, now) : it->t0;
	it->reach = (d - d0) + reach;
	auto f = lanes.find(it->lane);
	it->run = (f != lanes.end() && f->second.m[0] == STRAIGHT) ? it->pos + sim->run_of(it->lane) : 0;
	int why = _hide_why(it->lane, it->pos, it->reach, it->v);
	if (why != 0) {
		_park(it);
		_set_lat(it, why == 2);
		parked++;
		return true;
	}
	_plan(it);
	early_n++;
	return true;
}

// belt_items.gd's _cut_at_stop: a stop after the drawn tick that a moving item's record runs into; the record
// made again from where the item is now, ending at the stop (the stop stays waiting). Made once.
void BeltDrawNative::_cut_at_stop(Item *it, i64 key, i64 pos, i64 t0, i64 now) {
	if (cut_guard) {
		if (it->t0 > now) {
			return;
		}
		auto cr = _cut_resume_tick.find(it->uid);
		if (cr != _cut_resume_tick.end() && cr->second >= t0) {
			return;
		}
	}
	i64 ds = it->v * (t0 - it->t0);
	if (ds <= 0) {
		return;
	}
	Vector2i at = _advance(it->lane, it->pos, ds);
	i64 k = -1;
	if (at.y > 0 && (i64)at.x == key && pos >= (i64)at.y && pos - (i64)at.y < it->v) {
		k = pos - (i64)at.y;
	} else {
		for (i64 j = 0; j < it->v; j++) {
			Vector2i a2 = _advance(it->lane, it->pos, ds - j);
			if ((i64)a2.x == key && (i64)a2.y == pos) {
				k = j;
				break;
			}
		}
	}
	if (k < 0) {
		return;
	}
	ds -= k;
	if (ds >= it->reach) {
		return;
	}
	i64 d0 = std::max<i64>(0, std::min<i64>(it->v * (now - it->t0), ds));
	if (cut_guard && ds - d0 <= 0) {
		return;
	}
	Vector2i from = _advance(it->lane, it->pos, d0);
	int why = _hide_why(from.x, from.y, ds - d0, it->v);
	if (cut_guard && why != 0) {
		return;
	}
	it->lane = from.x;
	it->pos = from.y;
	it->t0 = d0 > 0 ? std::max<i64>(it->t0, now) : it->t0;
	it->reach = ds - d0;
	auto f = lanes.find(it->lane);
	it->run = (f != lanes.end() && f->second.m[0] == STRAIGHT) ? it->pos + sim->run_of(it->lane) : 0;
	early_stop_n++;
	if (why != 0) {
		_park(it);
		_set_lat(it, why == 2);
		parked++;
		return;
	}
	_plan(it);
}

void BeltDrawNative::_apply_one(i64 uid, i64 item, i64 stack, i64 key, i64 pos, i64 t0, i64 v, i64 reach, i64 run) {
	if (walk_handover) {
		ch_applied_lanes.insert(key);
	}
	Item **pit = items.get(uid);
	Item *it;
	bool fresh_item = pit == nullptr;
	if (fresh_item) {
		it = new Item();
		it->uid = uid;
		it->item_id = item;
		it->key = item;
		double a = _yaw_for(uid);
		it->c = std::cos(a);
		it->s = std::sin(a);
		it->parked = true;
		it->waits = later_tick && !waiting.empty() && waiting.count(uid) != 0;
		items.set(uid, it);
	} else {
		it = *pit;
		if (it->item_id != item) {
			it->item_id = item;
			_rekey(it, item);
		}
	}
	kept.erase(it);
	if (it->vkeep) {
		// (--belt-verify-keep) Back within its window: drawn on from where it is (eased below).
		it->vkeep = false;
		vkept.erase(it);
		it->hide_at = -1.0;
		keeps_back++;
		_mark(it);
	}
	if (hide_clear && !fresh_item && it->hide_at >= 0.0
			&& (cut_guard ? (double)t0 >= it->hide_at : (double)t0 > it->hide_at)) {
		// (A take that was a guess, or a hand that missed: the item was to be gone by now and a newer change still
		// places it, so it shows again.)
		it->hide_at = -1.0;
		_mark(it);
	}
	if (turn_id) {
		// (turn_id) Turned by its number along its run, as the lattice's slot that has it (belt_items.gd).
		auto nm = nums_of.find(uid);
		if (nm != nums_of.end() && nm->second != it->num) {
			it->num = nm->second;
			double na = beltn::lattice_turn(it->num, TURN_RUN);
			it->c = std::cos(na);
			it->s = std::sin(na);
		}
	}
	Vector3 pos3 = it->from;
	if (lod_split || fresh_item || it->parked) {
		Vector4 p_est = _point(key, (double)pos);
		pos3 = Vector3(p_est.x, p_est.y, p_est.z);
	}
	if (it->key >= 0) {
		int cur_b = (fresh_item || it->parked) ? -1 : BeltLatticeNative::band_of(it->key);
		i64 dk = _desired_3d_key(it, pos3, cur_b);
		if (fresh_item && model_cap == 0) {
			auto lkf = known.find(item);
			if (lkf == known.end() || lkf->second.turns) {
				dk = -item - 1;
			}
		}
		if (dk != it->key) {
			if (it->parked) {
				it->key = dk;
			} else {
				_rekey(it, dk);
			}
		}
	}
	_set_count(it, stack);
	// (side_glide) Through a side-load: where it is drawn now, to glide from.
	// (Its record's lane may be one behind: followed on to the lane it stood at the end of.)
	bool glide = false;
	i64 side_lane = 0;
	if (side_glide && !fresh_item && !it->parked && !it->hidden && it->lane != key && it->lane != 0 && sim != nullptr) {
		i64 l = it->lane;
		for (int hop = 0; hop < 16 && l != 0 && l != key; hop++) {
			if (sim->side_of(l) == key) {
				glide = true;
				side_lane = l;
				break;
			}
			l = sim->next_of(l);
		}
	}
	// (A change while it glides: the glide goes on from where it is drawn over what is left of it.)
	bool reglide = side_glide && !glide && !fresh_item && !it->parked && it->glide_end > fold_tick;
	Vector3 was = (glide || reglide) ? _at(it, fold_tick) : Vector3();
	// (--belt-verify-ease) Where it is drawn now, to ease from (not through a side-load: that slides; not on the
	// lattice's lanes: those draw no item of their own).
	bool ease_try = ease_on && !glide && !reglide && !fresh_item && !it->parked && !it->hidden && it->hide_at < 0.0
			&& it->show_at <= fold_tick && !lat.count(key) && !lat.count(it->lane);
	Vector3 ease_was = ease_try ? _at(it, fold_tick) : Vector3();
	// (side-slide2) Its drawn motion a tick now, to go on with (standing at the side belt's end: none).
	Vector3 vel0 = (glide || reglide) ? was - _at(it, fold_tick - 1.0) : Vector3();
	if (glide && !side_glide_quick && it->v > 0) {
		// (The game moves an item at the side belt's end onto the lane with its whole step on the next tick: drawn,
		// its record stands there until that change comes. Arrived within the last two ticks, it goes on at its
		// speed out of the side belt's end; waiting there longer, it starts from still.)
		double arrive = (double)it->t0 + (double)std::max<i64>(it->reach, 0) / (double)it->v;
		if ((double)Vector2(vel0.x, vel0.z).length() * 256.0 < 0.5 * (double)it->v && arrive >= fold_tick - 2.0) {
			Vector4 pa = _point(side_lane, 0.0);
			Vector4 pb = _point(side_lane, 16.0);
			Vector2 dir = Vector2(pa.x - pb.x, pa.z - pb.z).normalized();
			vel0 = Vector3(dir.x, 0.0f, dir.y) * (float)((double)it->v / 256.0);
		}
	}
	double glide_ticks = 0.0;
	if (glide && !side_glide_quick) {
		// (side-slide2) Over side_glide_len times the ticks its lane's speed takes to cross from where it is drawn
		// to the point it joins (a quarter tile across: 8 ticks on a yellow belt, so 24), and at least a tick
		// past where its old motion would have crossed. The slide's own course works out its pace.
		auto tf = lanes.find(key);
		auto sf = lanes.find(side_lane);
		i64 st = std::max<i64>(tf == lanes.end() ? 0 : (i64)tf->second.m[2], sf == lanes.end() ? 0 : (i64)sf->second.m[2]);
		double gv = (double)std::max<i64>(st, std::max<i64>(v, (i64)1));
		Vector4 dst = _point(key, (double)pos);
		double dist = std::max(32.0, (double)Vector2(was.x - dst.x, was.z - dst.z).length() * 256.0);
		glide_ticks = clampd(std::ceil(side_glide_len * dist / gv), 4.0, (double)(MAX_POINTS - 1));
	} else if (glide) {
		auto wf = lanes.find(it->lane);
		i64 st = wf == lanes.end() ? 0 : (i64)wf->second.m[2];
		double gv = (double)std::max<i64>(st, std::max<i64>(v, (i64)1));
		Vector4 dst = _point(key, (double)pos);
		double dist = (double)Vector2(was.x - dst.x, was.z - dst.z).length() * 256.0;
		glide_ticks = clampd(std::ceil(dist / gv), 2.0, 16.0);
	} else if (reglide) {
		glide_ticks = it->glide_end - fold_tick;
	}
	it->lane = key;
	it->pos = pos;
	it->t0 = t0;
	it->v = v;
	it->reach = reach;
	it->run = run;
	_touch(it);
	if (fresh_item) {
		double st = -1.0;
		auto sf = put_show.find(uid);
		if (sf != put_show.end()) {
			st = (double)sf->second;
		} else if (drop_glide) {
			auto hf = drop_handoffs.find(uid);
			if (hf != drop_handoffs.end()) {
				st = (double)hf->second;
			}
		}
		if (st > fold_tick) {
			it->show_at = st;
		}
	} else if (cut_guard && it->show_at >= 0.0) {
		if (it->show_at <= fold_tick || ((double)t0 <= fold_tick && !puts.count(uid) && !drop_handoffs.count(uid))) {
			it->show_at = -1.0;
			_mark(it);
		}
	}
	if (cut_guard && it->hide_at >= 0.0 && it->show_at >= 0.0 && it->hide_at <= it->show_at
			&& lanes.count(key) > 0 && ((double)t0 >= it->hide_at || it->hide_at <= fold_tick)) {
		it->hide_at = -1.0;
		_mark(it);
	}
	int why = _hide_why(key, pos, reach, v);
	if (why != 0) {
		if (!it->parked) {
			_park(it);
		}
		_set_lat(it, why == 2);
		parked++;
		return;
	}
	if (it->parked) {
		_unpark(it);
	}
	_plan(it);
	if ((glide || reglide) && glide_ticks > 0.0) {
		if (side_glide_quick) {
			_side_glide(it, was, glide_ticks);
		} else {
			_side_slide(it, was, vel0, glide_ticks);
		}
	} else if (ease_try) {
		_ease(it, ease_was);
	}
}

// (--belt-verify-ease, belt-predict P9; belt_items.gd Job._ease) The item, just planned from a correction, starts from
// `was` (where it was drawn) and comes onto its new motion with the offset easing out (smoothstep), at most ease_rate
// belt steps a tick (EASE_CAP at most) on top of its own motion, measured in ticks so any frame rate draws it alike. A
// correction backwards while it moves eases no faster than it moves (it never goes back over the ground); one backwards
// by more than EASE_HOLD_BACK holds still where it is drawn till its motion comes up to it. Standing, it eases either
// way. Smaller than EASE_MIN it is taken as it is; larger than ease_max it snaps (easing that far reads as a fast item).
// The record runs on a lead past the ease, so no renewal cuts the ease short. Its motion vectors are its record's.
bool BeltDrawNative::_ease(Item *it, const Vector3 &was) {
	if (it->hidden) {
		return false;
	}
	for (size_t j = 3; j < it->path.size(); j += 4) {
		if (it->path[j] < 0.5f) {
			return false;  // (under the ground somewhere along: as planned)
		}
	}
	double t_start = fold_tick;
	Vector3 base0 = _motion_at(it, t_start);
	Vector3 off = was - base0;
	double d = (double)off.length() * 256.0;
	if (d < EASE_MIN) {
		return false;
	}
	if (d > ease_max) {
		ease_snaps++;
		return false;
	}
	auto lf = lanes.find(it->lane);
	double st = lf == lanes.end() ? 0.0 : (double)lf->second.m[2];
	if (st <= 0.0) {
		st = 8.0;
	}
	double r = std::max(1.0, std::min(ease_rate * st, EASE_CAP));
	Vector3 m1 = _motion_at(it, t_start + 1.0) - base0;
	Vector2 mg(m1.x, m1.z);
	double vm = (double)mg.length() * 256.0;
	Vector2 dir = vm > 1e-6 ? mg.normalized() : _dir(it->lane);
	double along = ((double)off.x * (double)dir.x + (double)off.z * (double)dir.y) * 256.0;
	bool back = vm > 0.5 && along > 0.5 * d;
	double hold = -1.0;
	double T;
	if (back && d > EASE_HOLD_BACK) {
		for (double t = 0.25; t <= 120.0; t += 0.25) {
			Vector3 q = _motion_at(it, t_start + t) - was;
			if ((double)q.x * (double)dir.x + (double)q.z * (double)dir.y >= 0.0) {
				hold = t;
				break;
			}
		}
	}
	if (hold > 0.0) {
		T = hold;
		ease_holds++;
	} else if (back) {
		T = 1.5 * d / std::min(r, vm);
	} else {
		T = 1.5 * d / r;
	}
	T = std::max(T, 2.0);
	double D = T + (lead_on ? lead : 0.0) + 1.0;
	int n = (int)std::min<double>(MAX_POINTS - 1, std::max(2.0, std::ceil(D)));
	std::vector<float> path((size_t)(n + 1) * 4, 0.0f);
	for (int j = 0; j <= n; j++) {
		double s = D * j / n;
		Vector3 q;
		if (hold > 0.0) {
			q = s < T ? was : _motion_at(it, t_start + s);
		} else {
			double g = clampd(s / T, 0.0, 1.0);
			double f = 1.0 - g * g * (3.0 - 2.0 * g);
			q = _motion_at(it, t_start + s) + off * (float)f;
		}
		path[j * 4] = (float)((double)q.x - (double)was.x);
		path[j * 4 + 1] = (float)((double)q.y - (double)was.y);
		path[j * 4 + 2] = (float)((double)q.z - (double)was.z);
		path[j * 4 + 3] = 1.0f;
	}
	it->from = was;
	it->step = Vector3();
	it->path.swap(path);
	it->t_from = t_start;
	it->t_to = t_start + D;
	it->renew = it->t_to;
	renewing.set(it, true);
	it->ease_end = t_start + T;
	eases++;
	_mark(it);
	return true;
}

// (--belt-verify-keep) Items kept after an unconfirmed going go once their window is over (their record hid them on
// that tick) or once out of view.
void BeltDrawNative::_vkeep_sweep() {
	if (vkept.size() == 0) {
		return;
	}
	for (Item *it : vkept.key_list()) {
		if (it->parked || fold_tick >= it->hide_at) {
			vkept.erase(it);
			it->vkeep = false;
			keeps_expired++;
			_remove(it->uid);
		}
	}
}

// (side-slide2) Where the item's record has it at drawn tick t: its motion from (lane, pos) at t0, at v, at most
// reach, along its lanes (not clamped to the end of the plan drawn now, as _at is).
Vector3 BeltDrawNative::_motion_at(const Item *it, double t) {
	double d = it->v > 0 ? clampd((double)it->v * (t - (double)it->t0), 0.0, (double)std::max<i64>(it->reach, 0)) : 0.0;
	i64 di = (i64)std::floor(d);
	Vector2i q = _advance(it->lane, it->pos, di);
	Vector4 a = _point(q.x, (double)q.y);
	if (d - (double)di > 1e-6 && q.y > 0) {
		Vector4 b = _point(q.x, (double)q.y - 1.0);
		double u = d - (double)di;
		return Vector3((float)lerpd(a.x, b.x, u), (float)lerpd(a.y, b.y, u), (float)lerpd(a.z, b.z, u));
	}
	return Vector3(a.x, a.y, a.z);
}

// (side-slide2, the default hand-over) The item, just planned on the lane it was side-loaded onto (or changed while
// it slides), goes from `was` (where it is drawn now, moving vel0 a tick) to its simulated motion over `ticks`: the
// offset from its motion follows a cubic Hermite curve, from (was - motion, vel0 - motion's velocity) to nothing,
// so the course starts the way the item was going (on along the side belt, or still if it waited at its end) and
// ends on its lane's motion with the same velocity (no step, no kink). That course is then walked at an even
// pace that eases from the speed it had to the lane's speed, so no part of it darts (smoothstep over a few ticks
// did: up to 2.5x belt speed). The sim moves the item onto the lane in one tick, a quarter tile and its share of
// the lane ahead: walked over 3 crossings (side_glide_len) the slide is about 1.1-1.3x the belt's speed.
void BeltDrawNative::_side_slide(Item *it, const Vector3 &was, const Vector3 &vel0, double ticks) {
	it->glide_end = -1.0;
	if (it->hidden) {
		return;
	}
	double t_start = fold_tick;
	double T = std::max(2.0, ticks);
	Vector3 base0 = _motion_at(it, t_start);
	Vector3 off0 = was - base0;
	if ((double)Vector2(off0.x, off0.z).length() * 256.0 < 2.0) {
		return;
	}
	Vector3 vb = _motion_at(it, t_start + 1.0) - base0;
	Vector3 m0 = (vel0 - vb) * (float)T;
	const int K = 96;
	std::vector<Vector3> pts((size_t)K + 1);
	std::vector<double> arc((size_t)K + 1, 0.0);
	for (int j = 0; j <= K; j++) {
		double s = (double)j / K;
		double h00 = 2.0 * s * s * s - 3.0 * s * s + 1.0;
		double h10 = s * s * s - 2.0 * s * s + s;
		pts[j] = _motion_at(it, t_start + T * s) + off0 * (float)h00 + m0 * (float)h10;
		if (j > 0) {
			arc[j] = arc[j - 1] + (double)Vector2(pts[j].x - pts[j - 1].x, pts[j].z - pts[j - 1].z).length();
		}
	}
	double L = arc[K];
	int n = (int)std::min<double>(MAX_POINTS - 1, std::max(2.0, std::ceil(T)));
	std::vector<float> path((size_t)(n + 1) * 4, 0.0f);
	// The pace along the course: a cubic from 0 to 1 whose ends' slopes are the speeds it starts and ends with
	// (as fractions of the course a glide's length), kept to 3 so it never runs back.
	double a = L > 1e-6 ? clampd((double)Vector2(vel0.x, vel0.z).length() * T / L, 0.0, 3.0) : 1.0;
	double b = L > 1e-6 ? clampd((double)Vector2(vb.x, vb.z).length() * T / L, 0.0, 3.0) : 1.0;
	int k = 0;
	for (int j = 0; j <= n; j++) {
		double g = (double)j / n;
		double p = (-2.0 * g * g * g + 3.0 * g * g) + a * (g * g * g - 2.0 * g * g + g) + b * (g * g * g - g * g);
		p = clampd(p, 0.0, 1.0);
		Vector3 q;
		if (L <= 1e-6 || j == n) {
			q = j == n ? pts[K] : pts[(size_t)std::lround(g * K)];
		} else {
			double want = p * L;
			while (k < K - 1 && arc[k + 1] < want) {
				k++;
			}
			while (k > 0 && arc[k] > want) {
				k--;
			}
			double seg = arc[k + 1] - arc[k];
			double u = seg > 1e-9 ? clampd((want - arc[k]) / seg, 0.0, 1.0) : 0.0;
			q = pts[k] + (pts[k + 1] - pts[k]) * (float)u;
		}
		path[j * 4] = (float)((double)q.x - (double)was.x);
		path[j * 4 + 1] = (float)((double)q.y - (double)was.y);
		path[j * 4 + 2] = (float)((double)q.z - (double)was.z);
		path[j * 4 + 3] = 1.0f;
	}
	it->from = was;
	it->step = Vector3();
	it->path.swap(path);
	it->t_from = t_start;
	it->t_to = t_start + T;
	it->renew = it->t_to;
	renewing.set(it, true);
	it->glide_end = it->t_to;
	side_glides++;
	_mark(it);
}

// (side_glide) The item, just planned on the lane it was side-loaded onto, starts from `was` (where it was drawn on
// the side lane) and comes onto its planned motion over the ticks the side lane's step takes to cover the distance
// (at least 2, at most 16), the offset easing out; then its plan is renewed as usual. Factorio draws the item
// moving off the side belt's end onto the lane; the simulation moves it there in one tick.
void BeltDrawNative::_side_glide(Item *it, const Vector3 &was, double ticks) {
	it->glide_end = -1.0;
	if (it->hidden) {
		return;
	}
	double t_start = fold_tick;
	Vector3 now = _at(it, t_start);
	Vector3 off = was - now;
	off.y = 0.0f;
	double dist = (double)off.length() * 256.0;
	if (dist < 4.0) {
		return;
	}
	int n = (int)std::min<double>(MAX_POINTS - 1, std::max(2.0, std::ceil(ticks)));
	std::vector<float> path((size_t)(n + 1) * 4, 0.0f);
	for (int j = 0; j <= n; j++) {
		double g = (double)j / n;
		double ease = 1.0 - g * g * (3.0 - 2.0 * g);
		Vector3 q = _at(it, t_start + ticks * g) + off * (float)ease;
		path[j * 4] = (float)((double)q.x - (double)was.x);
		path[j * 4 + 1] = (float)((double)q.y - (double)was.y);
		path[j * 4 + 2] = (float)((double)q.z - (double)was.z);
		path[j * 4 + 3] = 1.0f;
	}
	it->from = was;
	it->step = Vector3();
	it->path.swap(path);
	it->t_from = t_start;
	it->t_to = t_start + ticks;
	it->renew = it->t_to;
	renewing.set(it, true);
	it->glide_end = it->t_to;
	side_glides++;
	_mark(it);
}

// ---------------------------------------------------------------- records of motion

void BeltDrawNative::_plan(Item *it) {
	it->ease_end = -1.0;
	Vector4 p0 = _point(it->lane, (double)it->pos);
	it->from = Vector3(p0.x, p0.y, p0.z);
	it->t_from = (double)it->t0;
	it->renew = -1.0;
	renewing.erase(it);
	it->path.clear();
	it->hidden = p0.w < 0.5f;
	_mark(it);
	_touch(it);
	auto lf = lanes.find(it->lane);
	if (lf != lanes.end() && it->pos > lf->second.m[1]) {
		it->hidden = true;
		it->step = Vector3();
		i64 behind = it->pos - lf->second.m[1];
		if (it->v <= 0 || it->reach <= behind) {
			it->t_to = it->t_from;
			return;
		}
		if (!lead_on) {
			it->t_to = it->t_from + (double)behind / (double)it->v;
			it->renew = it->t_to;
			renewing.set(it, true);
			return;
		}
		_plan_path(it, std::min<i64>(it->reach, behind + (i64)std::ceil((double)it->v * 2.0 * lead)));
		return;
	}
	if (it->v <= 0 || it->reach <= 0) {
		it->step = Vector3();
		it->t_to = it->t_from;
		return;
	}
	if (!it->hidden && it->run >= it->reach && _straight_kind(it->lane)) {
		Vector2 dir = _dir(it->lane);
		i64 glide = _split_glide(it, it->reach);
		double d = (double)(it->reach + glide) / 256.0;
		it->step = Vector3((float)((double)dir.x * d), 0.0f, (float)((double)dir.y * d));
		it->t_to = it->t_from + (double)(it->reach + glide) / (double)it->v;
		return;
	}
	int kind = lf != lanes.end() ? lf->second.m[0] : OTHER;
	i64 d;
	if (!it->hidden && it->run > 0 && kind == STRAIGHT) {
		d = std::min<i64>(it->run, it->reach);
	} else {
		d = std::min<i64>(it->pos, it->reach);
	}
	if (lead_on && d > 0 && d < it->reach && (double)d / (double)it->v < lead) {
		_plan_path(it, std::min<i64>(it->reach, std::max<i64>(d + (i64)std::ceil((double)it->v * lead), (i64)std::ceil((double)it->v * 2.0 * lead))));
		return;
	}
	if (d <= 0) {
		i64 nx = sim->next_of(it->lane);
		auto nf = (nx == 0) ? lanes.end() : lanes.find(nx);
		if (nx == 0 || nf == lanes.end() || plan_depth > 8) {
			it->step = Vector3();
			it->t_to = it->t_from;
			return;
		}
		it->lane = nx;
		it->pos = nf->second.m[1];
		plan_depth++;
		_plan(it);
		plan_depth--;
		return;
	}
	it->t_to = it->t_from + (double)d / (double)it->v;
	if (kind == CURVE && !it->hidden) {
		auto ca = arcs.find(it->lane);
		double spacing = (ca != arcs.end() && ca->second.prof.on) ? CURVE_SPACING : SPACING;
		int n = (int)std::ceil((double)d / (spacing * 256.0));
		n = std::max(1, std::min(n, MAX_POINTS - 1));
		it->path.assign((size_t)(n + 1) * 4, 0.0f);
		for (int j = 0; j <= n; j++) {
			Vector4 q = _point(it->lane, (double)it->pos - (double)d * j / n);
			it->path[j * 4] = (float)((double)q.x - (double)it->from.x);
			it->path[j * 4 + 1] = 0.0f;
			it->path[j * 4 + 2] = (float)((double)q.z - (double)it->from.z);
			it->path[j * 4 + 3] = q.w;
		}
		it->step = Vector3();
	} else {
		Vector2 dir = _dir(it->lane);
		i64 glide = d >= it->reach ? _split_glide(it, d) : 0;
		double dd = (double)(d + glide) / 256.0;
		it->step = Vector3((float)((double)dir.x * dd), 0.0f, (float)((double)dir.y * dd));
		it->t_to += (double)glide / (double)it->v;
	}
	if (d < it->reach) {
		it->renew = it->t_to;
		renewing.set(it, true);
	}
}

// (split_glide) How far past a splitter input's exit an item whose motion ends there goes on: a tick's travel. The
// simulation sends its crossing into an output on the tick it happens, at 77 less what was left of its step (an item 3
// short moving 8 lands at 72: docs/BELT-RULES.md section 6), so the input's record ended at the exit up to a tick before
// that change began: each item stood at the splitter's middle for most of a tick and then jumped ahead (in the owner's
// test setup, every item through a splitter). Its half's output goes on straight ahead from there (input position 0 is
// output position 77), so the item glides on into it until the change's record takes over; one crossing to the other
// half jumps across from there, as before. 0: not a splitter input, not ending at its exit, or off
// (--belt-draw-split-glide=off).
i64 BeltDrawNative::_split_glide(const Item *it, i64 d) const {
	if (!split_glide || it->v <= 0 || d != it->pos) {
		return 0;
	}
	auto lf = lanes.find(it->lane);
	if (lf == lanes.end() || lf->second.m[0] != SPLIT_IN) {
		return 0;
	}
	return it->v;
}

void BeltDrawNative::_plan_path(Item *it, i64 dist) {
	int n = (int)std::ceil((double)dist / (SPACING * 256.0));
	n = std::max(1, std::min(n, MAX_POINTS - 1));
	double piece = (double)dist / n;
	std::vector<float> path((size_t)(n + 1) * 4, 0.0f);
	std::vector<uint8_t> shows(n + 1, 0);
	std::vector<i64> at(n + 1, 0);
	std::vector<i64> keys(n + 1, 0);
	bool any = false;
	for (int j = 0; j <= n; j++) {
		Vector2i q = _advance(it->lane, it->pos, roundi(piece * j));
		auto mf = lanes.find(q.x);
		bool has_m = mf != lanes.end();
		Vector4 w = _point(q.x, (double)q.y);
		bool on = w.w > 0.5f && has_m && q.y <= mf->second.m[1];
		if (has_m && q.y > mf->second.m[1]) {
			Vector4 inner = _point(q.x, (double)std::max(mf->second.m[1] - 32, 0));
			Vector2 back = Vector2((float)((double)w.x - (double)inner.x), (float)((double)w.z - (double)inner.z)).normalized() *
					(float)((double)(q.y - mf->second.m[1]) / 256.0);
			w.x = (float)((double)w.x + (double)back.x);
			w.z = (float)((double)w.z + (double)back.y);
		}
		path[j * 4] = (float)((double)w.x - (double)it->from.x);
		path[j * 4 + 1] = 0.0f;
		path[j * 4 + 2] = (float)((double)w.z - (double)it->from.z);
		path[j * 4 + 3] = on ? 1.0f : 0.0f;
		shows[j] = on ? 1 : 0;
		at[j] = q.y;
		keys[j] = q.x;
		any = any || on;
	}
	for (int j = 0; j < n; j++) {
		if (shows[j] == shows[j + 1]) {
			continue;
		}
		auto mf = lanes.find(keys[j]);
		double b = (mf != lanes.end() && at[j] > mf->second.m[1]) ? (double)(at[j] - mf->second.m[1]) : (double)at[j];
		double f = clampd(b / piece, 0.0, 1.0);
		if (shows[j] == 1) {
			path[j * 4 + 3] = (float)(0.5 + f);
			path[(j + 1) * 4 + 3] = (float)(f - 0.5);
		} else {
			path[j * 4 + 3] = (float)(0.5 - f);
			path[(j + 1) * 4 + 3] = (float)(1.5 - f);
		}
	}
	it->t_to = it->t_from + (double)dist / (double)it->v;
	it->step = Vector3();
	it->hidden = !any;
	if (any) {
		it->path.swap(path);
	} else {
		it->path.clear();
	}
	if (dist < it->reach) {
		it->renew = it->t_to;
		renewing.set(it, true);
	}
}

void BeltDrawNative::_renew() {
	if (renewing.size() == 0) {
		return;
	}
	i64 now = (i64)std::floor(fold_tick);
	for (Item *it : renewing.key_list()) {
		if (it->renew < 0.0 || fold_tick + (lead_on ? lead : 0.0) < it->renew) {
			continue;
		}
		i64 d = it->v * (now - it->t0);
		if (d >= it->reach || it->v <= 0) {
			renewing.erase(it);
			continue;
		}
		if (d <= 0) {
			continue;
		}
		Vector2i at = _advance(it->lane, it->pos, d);
		it->lane = at.x;
		it->pos = at.y;
		it->reach -= d;
		auto f = lanes.find(it->lane);
		it->run = (f != lanes.end() && f->second.m[0] == STRAIGHT) ? it->pos + sim->run_of(it->lane) : 0;
		it->t0 = now;
		_plan(it);
		renewed++;
	}
}

void BeltDrawNative::_keep_or_drop() {
	held_chunks.clear();
	kept_chunks.clear();
	if (kept.size() == 0) {
		return;
	}
	std::unordered_set<i64> live_lanes;
	if (walk_handover && far_hold && !fresh_lanes.empty()) {
		for (Item *other : items.val_list()) {
			if (!kept.has(other) && !other->vkeep && (!other->parked || other->lat) && other->lane != 0) {
				live_lanes.insert(other->lane);
			}
		}
	}
	for (Item *it : kept.key_list()) {
		Vector2i c = *kept.get(it);
		i64 ck = _chunk_key(c.x, c.y);
		it->kept++;
		bool go;
		if (far_hold) {
			// (belt_items.gd Job._keep_or_drop / hold_drop) a far icon on its belt's tile, its spot back in the
			// square, far icons off, or kept KEEP_HOLD_MSEC.
			bool built = far_built.count(ck) > 0;
			bool icon = built && far_tiles_known.count(ck) && far_tiles.count(_chunk_key((int)std::floor((double)it->from.x), (int)std::floor((double)it->from.z)));
			Vector3 sq = square;
			bool inside = sq.z >= 0.0f && std::fabs((double)it->from.x - (double)sq.x) <= (double)sq.z && std::fabs((double)it->from.z - (double)sq.y) <= (double)sq.z;
			if (walk_handover && inside && snapped_lanes.count(it->lane) == 0
					&& fresh_lanes.count(it->lane) > 0 && live_lanes.count(it->lane) == 0) {
				inside = false;
			}
			go = !far_given || icon || inside || now_msec - it->kept_at > KEEP_HOLD_MSEC;
			if (!go) {
				kept_chunks.insert(ck);
				if (!built) {
					held_chunks.insert(ck);
				}
			}
		} else {
			go = it->kept > KEEP_UPDATES || !far_given || far_built.count(ck);
			if (!go) {
				held_chunks.insert(ck);
			}
		}
		if (go) {
			kept.erase(it);
			_remove(it->uid);
		}
	}
}

void BeltDrawNative::_remove(i64 uid) {
	nums_of.erase(uid);
	Item **pit = items.get(uid);
	if (pit == nullptr) {
		return;
	}
	Item *it = *pit;
	if (dumping) {
		dump_gone.push_back(uid);
	}
	_unplace(it);
	items.erase(uid);
	pathed.erase(it);
	_free_path(it);
	renewing.erase(it);
	kept.erase(it);
	vkept.erase(it);
	lat_items.erase(it);
	// (GDScript's Item lives on while anything refers to it; here only `dirty` can, and _write lets it go.)
	if (it->dirty) {
		it->uid = -1;
	} else {
		delete it;
	}
}

void BeltDrawNative::_free_path(Item *it) {
	if (it->path_at < 0) {
		return;
	}
	path_free[it->path_cap].push_back(it->path_at);
	it->path_at = -1;
	it->path_cap = 0;
}

void BeltDrawNative::_mark(Item *it) {
	if (!it->dirty) {
		it->dirty = true;
		dirty.push_back(it);
	}
}

BeltDrawNative::Kind *BeltDrawNative::_kind_of(i64 key) {
	Kind **pk = kinds.get(key);
	return pk == nullptr ? nullptr : *pk;
}

void BeltDrawNative::_set_count(Item *it, i64 n) {
	n = std::max<i64>(1, std::min<i64>(n, MAX_STACK));
	it->count = (int)n;
	if (it->slot < 0 || (i64)it->layers.size() == n - 1) {
		return;
	}
	Kind *kind = _kind_of(it->key);
	while ((i64)it->layers.size() > n - 1) {
		int gone = it->layers.back();
		it->layers.pop_back();
		it->layer_stamp.pop_back();
		kind->slots[gone] = SlotRef();
		kind->free.push_back(gone);
		kind->emptied.push_back(gone);
	}
	while ((i64)it->layers.size() < n - 1) {
		int k = (int)it->layers.size() + 1;
		it->layers.push_back(-1);
		it->layer_stamp.push_back(0);
		it->layers[k - 1] = _put(kind, SlotRef{ it, k });
	}
}

void BeltDrawNative::_place(Item *it) {
	Kind *kind = _kind_of(it->key);
	if (kind == nullptr) {
		kind = new Kind();
		kinds.set(it->key, kind);
	}
	it->slot = _put(kind, SlotRef{ it, 0 });
}

void BeltDrawNative::_set_unpark_key(Item *it, const Vector3 &pos) {
	if (model_cap < 0 && it->key < 0) {
		it->key = it->item_id;
	}
	if (lod_split && it->key >= 0) {
		it->key = _desired_3d_key(it, pos, -1);
	}
}

// (band_sweep, belt_items.gd Job._sweep_bands) A slice of the items: a model whose distance band is no longer
// where it is drawn now takes the band's kind; icons (past Items in 3D's cap) and parked items are left as they are.
void BeltDrawNative::_sweep_bands() {
	if (band_i >= band_list.size()) {
		band_list = items.key_list();
		band_i = 0;
	}
	size_t total = band_list.size();
	size_t n = std::min(total - band_i, std::max(BAND_SWEEP_MIN, (total + BAND_SWEEP_JOBS - 1) / BAND_SWEEP_JOBS));
	for (size_t j = 0; j < n; j++) {
		Item **pp = items.get(band_list[band_i + j]);
		if (pp == nullptr || *pp == nullptr) {
			continue;
		}
		Item *it = *pp;
		if (it->parked || it->key < 0) {
			continue;
		}
		i64 dk = _desired_3d_key(it, _at(it, fold_tick), BeltLatticeNative::band_of(it->key));
		if (dk != it->key) {
			_rekey(it, dk);
		}
	}
	band_i += n;
	if (band_i >= total) {
		band_list.clear();
		band_i = 0;
	}
}

i64 BeltDrawNative::_desired_3d_key(const Item *it, const Vector3 &pos, int cur_band) const {
	i64 mk = _model_key(it);
	if (!lod_split) {
		return mk;
	}
	auto lk = known.find(it->item_id);
	if (lk != known.end() && !lk->second.turns) {
		return mk;
	}
	double d = (double)pos.distance_to(lod_anchor);
	return BeltLatticeNative::band_key(mk, BeltLatticeNative::band_for_dist(it->uid, d, lod_d1, lod_d2, lod_jit, cur_band));
}

void BeltDrawNative::_cap_models() {
	sim_3d = 0;
	sim_eligible = 0;
	if (model_cap == 0) {
		if (!sim_cap_d2.empty()) {
			sim_cap_d2.clear();
			sim_d2_dirty = true;
		}
		for (Item *it : items.val_list()) {
			auto lk = known.find(it->item_id);
			bool icon_only = lk != known.end() && !lk->second.turns;
			i64 target = icon_only ? _model_key(it) : (-it->item_id - 1);
			if (it->key != target) {
				_rekey(it, target);
			}
			if (!icon_only && !it->parked && (!lat_cap_near || !lat.count(it->lane))) {
				sim_eligible++;
			}
		}
		return;
	}
	if (model_cap < 0) {
		if (!sim_cap_d2.empty()) {
			sim_cap_d2.clear();
			sim_d2_dirty = true;
		}
		for (Item *it : items.val_list()) {
			auto lk = known.find(it->item_id);
			bool icon_only = lk != known.end() && !lk->second.turns;
			if (icon_only) {
				i64 mk = _model_key(it);
				if (it->key != mk) {
					_rekey(it, mk);
				}
				continue;
			}
			if (it->parked) {
				if (it->key < 0) {
					it->key = it->item_id;
				}
				continue;
			}
			i64 dk = _desired_3d_key(it, band_sweep ? _at(it, fold_tick) : it->from, it->key >= 0 ? BeltLatticeNative::band_of(it->key) : -1);
			if (it->key != dk) {
				_rekey(it, dk);
			}
			if (!lat.count(it->lane)) {
				sim_eligible++;
				sim_3d++;
			}
		}
		return;
	}
	Vector2 c(square.x, square.y);
	std::vector<Item *> sel;
	std::vector<float> dists;
	std::vector<float> order;
	std::vector<char> models;
	double lat_keep = (!std::isfinite(lat_limit_d2) || lat_limit_d2 < 0.0) ? lat_limit_d2 : std::pow(std::sqrt(lat_limit_d2) + CAP_SLACK, 2.0);
	for (Item *it : items.val_list()) {
		auto lk = known.find(it->item_id);
		if (lk != known.end() && !lk->second.turns) {
			i64 mk = _model_key(it);
			if (it->key != mk) {
				_rekey(it, mk);
			}
			continue;
		}
		if (it->parked) {
			continue;
		}
		bool was_3d = it->key >= 0;
		Vector3 at = band_sweep ? _at(it, fold_tick) : it->from;  // (where it is now: a straight run's record starts far back)
		float d;
		if (cam_led) {
			double margin = CAM_MARGIN + (was_3d ? CAP_SLACK : 0.0);
			d = cam_pos.distance_squared_to(at);
			for (const Plane &pl : cam_planes) {
				if ((double)pl.distance_to(at) > margin) {
					d = INFINITY;
					break;
				}
			}
		} else {
			d = c.distance_squared_to(Vector2(at.x, at.z));
		}
		if (lat_cap_near && lat.count(it->lane)) {
			bool want_lat = std::isfinite(d) && (double)d <= (was_3d ? lat_keep : lat_limit_d2);
			i64 target_lat = want_lat ? _desired_3d_key(it, at, was_3d ? BeltLatticeNative::band_of(it->key) : -1) : (-it->item_id - 1);
			if (it->key != target_lat) {
				_rekey(it, target_lat);
			}
			continue;
		}
		sim_eligible++;
		sel.push_back(it);
		models.push_back(was_3d ? 1 : 0);
		dists.push_back(d);
		if (d < INFINITY) {
			order.push_back(d);
		}
	}
	if (cap_fast && lat.empty()) {
		if (sim_cap > 0 && (int)order.size() > sim_cap) {
			std::nth_element(order.begin(), order.begin() + (sim_cap - 1), order.end());
		}
		if (!sim_cap_d2.empty()) {
			sim_cap_d2.clear();
			sim_d2_dirty = true;
		}
	} else {
		std::sort(order.begin(), order.end());
		if (order != sim_cap_d2) {
			sim_cap_d2 = order;
			sim_d2_dirty = true;
		}
	}
	if (sel.empty()) {
		return;
	}
	double limit = INFINITY;
	if (sim_cap < (int)order.size()) {
		limit = sim_cap > 0 ? (double)order[std::max(sim_cap - 1, 0)] : -1.0;
	}
	double keep = (limit == INFINITY || limit < 0.0) ? limit : std::pow(std::sqrt(limit) + CAP_SLACK, 2.0);
	for (size_t i = 0; i < sel.size(); i++) {
		Item *it = sel[i];
		bool was_3d = models[i] == 1;
		double d = (double)dists[i];
		bool want = d < INFINITY && d <= (was_3d ? keep : limit);
		if (want) {
			sim_3d++;
		}
		i64 target = want ? _desired_3d_key(it, band_sweep ? _at(it, fold_tick) : it->from, was_3d ? BeltLatticeNative::band_of(it->key) : -1) : (-it->item_id - 1);
		if (it->key != target) {
			_rekey(it, target);
		}
	}
}

// belt_items.gd Job._cam_moved
bool BeltDrawNative::_cam_moved() const {
	if (cam_led != capped_cam) {
		return true;
	}
	return cam_led && ((double)cam_pos.distance_squared_to(capped_cam_pos) > CAM_STEP * CAM_STEP || (double)cam_dir.dot(capped_cam_dir) < CAM_TURN);
}

// belt_items.gd Job._model_key: the item with the variant of its model who it is picks, as its turn.
i64 BeltDrawNative::_model_key(const Item *it) const {
	auto lk = known.find(it->item_id);
	i64 n = lk != known.end() ? lk->second.variants : 0;
	if (n < 2) {
		return it->item_id;
	}
	i64 v = it->num >= 0 ? beltn::lattice_variant(it->num, TURN_RUN, n) : beltn::lattice_variant(it->uid, 0, n);
	return it->item_id + v * VARIANT_STEP;
}

void BeltDrawNative::_rekey(Item *it, i64 key) {
	if (it->parked) {
		it->key = key;
		return;
	}
	i64 n = it->count;
	_unplace(it);
	it->key = key;
	_place(it);
	it->count = 1;
	_set_count(it, n);
	_mark(it);
}

int BeltDrawNative::_put(Kind *kind, SlotRef e) {
	int slot;
	if (kind->free.empty()) {
		slot = (int)kind->slots.size();
		kind->slots.push_back(e);
	} else {
		slot = kind->free.back();
		kind->free.pop_back();
		kind->slots[slot] = e;
	}
	kind->fresh.push_back(e);
	return slot;
}

void BeltDrawNative::_unplace(Item *it) {
	Kind *kind = _kind_of(it->key);
	if (kind == nullptr) {
		return;
	}
	if (it->slot >= 0) {
		kind->slots[it->slot] = SlotRef();
		kind->free.push_back(it->slot);
		kind->emptied.push_back(it->slot);
		it->slot = -1;
	}
	for (int s : it->layers) {
		if (s < 0) {
			continue;
		}
		kind->slots[s] = SlotRef();
		kind->free.push_back(s);
		kind->emptied.push_back(s);
	}
	it->layers.clear();
	it->layer_stamp.clear();
}

// ---------------------------------------------------------------- writing

void BeltDrawNative::_write() {
	writes++;
	int writing = writes;
	std::vector<SlotRef> batch;
	for (Item *it : dirty) {
		if (it->path.empty() || it->uid < 0) {
			pathed.erase(it);
			_free_path(it);
			continue;
		}
		pathed.insert(it);
		int k = (int)(it->path.size() / 4);
		if (it->path_at < 0 || it->path_cap < k) {
			_free_path(it);
			int cap = 8;
			while (cap < k) {
				cap *= 2;
			}
			auto fl = path_free.find(cap);
			if (fl != path_free.end() && !fl->second.empty()) {
				it->path_at = fl->second.back();
				fl->second.pop_back();
			} else if (path_top + cap <= PATH_WIDTH * MAX_ROWS) {
				it->path_at = path_top;
				path_top += cap;
				if ((int)path_tex.size() < path_top * 4) {
					int rows = 1;
					while (rows * PATH_WIDTH < path_top) {
						rows *= 2;
					}
					path_tex.resize((size_t)rows * PATH_WIDTH * 4, 0.0f);
				}
			}
			it->path_cap = it->path_at >= 0 ? cap : 0;
		}
		it->code = 0.0;
		if (it->path_at >= 0) {
			size_t o = (size_t)it->path_at * 4;
			for (size_t q = 0; q < it->path.size(); q++) {
				path_tex[o + q] = it->path[q];
			}
			it->code = 1.0 + (double)it->path_at * 64 + (k - 2);
			path_dirty = true;
		}
		it->code_at = writing;
	}
	std::unordered_set<i64> unknown_seen;
	for (i64 item_id : kinds.key_list()) {
		Kind *kind = *kinds.get(item_id);
		i64 lk_id = BeltLatticeNative::look_key(item_id);
		auto lk = known.find(lk_id);
		bool relooked = relook.count(lk_id) > 0;
		if (full || relooked) {
			kind->known = false;
		}
		if (!kind->known && lk != known.end()) {
			kind->known = true;
			kind->lift = lk->second.lift;
			kind->pile = lk->second.pile;
			kind->fresh.clear();
			for (const SlotRef &e : kind->slots) {
				if (e.it != nullptr) {
					kind->fresh.push_back(e);
				}
			}
		}
		_compact(kind);
		int n = (int)kind->slots.size();
		if (n > kind->cap || kind->base < 0) {
			int cap = MIN_RUN;
			while (cap < std::max(n, kind->cap * 2)) {
				cap *= 2;
			}
			int nb = records.alloc(cap);
			if (kind->base >= 0) {
				records.copy(kind->base, nb, kind->cap);
				records.release(kind->base, kind->cap);
			}
			for (int i = kind->cap; i < cap; i++) {
				records.hide(nb + i);
			}
			kind->base = nb;
			kind->cap = cap;
		}
		if (!kind->known) {
			if (!unknown_seen.count(lk_id)) {
				unknown_seen.insert(lk_id);
				unknown.push_back(lk_id);
			}
			continue;
		}
		for (int i : kind->emptied) {
			if (i < kind->cap) {
				records.hide(kind->base + i);
			}
		}
		kind->emptied.clear();
		for (const SlotRef &e : kind->fresh) {
			int slot = e.k == 0 ? e.it->slot : ((int)e.it->layers.size() >= e.k ? e.it->layers[e.k - 1] : -1);
			if (slot >= 0) {
				batch.push_back(e);
			}
		}
		kind->fresh.clear();
		Vector3i told(kind->base, n, kind->cap);
		if (full || relooked || told != kind->told) {
			kind->told = told;
			Array w;
			w.push_back(item_id);
			w.push_back(kind->base);
			w.push_back(n);
			w.push_back(kind->cap);
			written.push_back(w);
		}
	}
	std::vector<Item *> gone_items;
	for (Item *it : dirty) {
		it->dirty = false;
		if (it->uid < 0) {
			gone_items.push_back(it);
			continue;
		}
		if (it->slot < 0) {
			continue;
		}
		Kind *kind = _kind_of(it->key);
		if (kind == nullptr || !kind->known) {
			continue;
		}
		batch.push_back(SlotRef{ it, 0 });
		if (!pile_one) {
			for (size_t k = 0; k < it->layers.size(); k++) {
				batch.push_back(SlotRef{ it, (int)k + 1 });
			}
		}
	}
	dirty.clear();
	_records(batch, writing);
	for (Item *it : gone_items) {
		delete it;
	}
	if (path_dirty && !path_tex.empty()) {
		path_dirty = false;
		PackedByteArray bytes;
		bytes.resize((int64_t)path_tex.size() * 4);
		memcpy(bytes.ptrw(), path_tex.data(), path_tex.size() * 4);
		paths = Image::create_from_data(PATH_WIDTH, (int)(path_tex.size() / 4 / PATH_WIDTH), false, Image::FORMAT_RGBAF, bytes);
	}
}

void BeltDrawNative::_records(const std::vector<SlotRef> &batch, int writing) {
	float *d = records.data.data();
	i64 n = 0;
	for (const SlotRef &e : batch) {
		Item *it = e.it;
		int slot;
		int *stamp;
		if (e.k == 0) {
			slot = it->slot;
			stamp = &it->stamp;
		} else {
			if ((int)it->layers.size() < e.k) {
				continue;
			}
			slot = it->layers[e.k - 1];
			stamp = &it->layer_stamp[e.k - 1];
		}
		if (slot < 0 || *stamp == writing) {
			continue;
		}
		*stamp = writing;
		n++;
		Kind *kind = _kind_of(it->key);
		int r = kind->base + slot;
		size_t o = (size_t)r * FLOATS;
		if (e.k > 0 && pile_one) {
			// (Its own turn in texel 2: item_cards.gd turn_for(uid, k), cards and blocks too.)
			for (int q = 0; q < FLOATS; q++) {
				d[o + q] = 0.0f;
			}
			double a = std::atan2(it->s, it->c) + PILE_TURN * (double)e.k;
			d[o + 8] = (float)std::cos(a);
			d[o + 9] = (float)std::sin(a);
			d[o + 12] = (float)(it->slot - slot);
			d[o + 13] = (float)e.k;
			d[o + 14] = (float)kind->pile;
			records.mark(r / records.per_page);
			continue;
		}
		// Every item turns, models, icon cards and blocks alike (item_cards.gd turn_for).
		double c = it->c;
		double s = it->s;
		double lift = (double)kind->lift.y + LAYER_STEP * (double)(it->uid % LAYERS);
		if (e.k > 0) {
			// (--belt-draw-pile=off: the copy's own record, a step higher and turned PILE_TURN more each.)
			lift += kind->pile * (double)e.k;
			double a = std::atan2(it->s, it->c) + PILE_TURN * (double)e.k;
			c = std::cos(a);
			s = std::sin(a);
		}
		double code = 0.0;
		bool lat_stand_edge = (it->v == 0 && it->pos < 4 && lat.count(it->lane) > 0);
		bool hide_before_show = (it->hide_at >= 0.0 && it->show_at >= 0.0 && it->hide_at <= it->show_at);
		bool live_active = cut_guard && hide_before_show
				&& (it->show_at <= fold_tick || (!it->vkeep && lanes.count(it->lane) > 0 && sim != nullptr && sim->has_uid(it->uid)));
		if (it->hidden || lat_stand_edge || (hide_before_show && !live_active)) {
			code = (double)HIDDEN;
		} else if (!it->path.empty()) {
			code = it->code;
		}
		d[o] = it->from.x;
		d[o + 1] = it->from.y;
		d[o + 2] = it->from.z;
		d[o + 3] = (float)(it->t_from - base);
		d[o + 4] = it->step.x;
		d[o + 5] = it->step.y;
		d[o + 6] = it->step.z;
		d[o + 7] = (float)(it->t_to - base);
		d[o + 8] = (float)c;
		d[o + 9] = (float)s;
		d[o + 10] = (float)lift;
		d[o + 11] = (float)code;
		d[o + 12] = 0.0f;
		d[o + 13] = 0.0f;
		d[o + 14] = 0.0f;
		double eff_hide = it->hide_at;
		double eff_show = it->show_at;
		if (cut_guard && !it->vkeep && lanes.count(it->lane) > 0 && sim != nullptr && sim->has_uid(it->uid)) {
			if (eff_show >= 0.0 && eff_show <= fold_tick) {
				eff_show = -1.0;
			}
			if (eff_hide >= 0.0 && (eff_hide <= fold_tick || (eff_show >= 0.0 && eff_hide <= eff_show))) {
				eff_hide = -1.0;
			}
		}
		d[o + 15] = eff_hide >= 0.0 ? (float)(eff_hide - base) : (eff_show >= 0.0 ? (float)(base - eff_show) : 0.0f);
		records.mark(r / records.per_page);
		if (dumping && e.k == 0) {
			i64 ids[8] = { it->uid, it->item_id, it->count, it->lane, it->pos, it->t0, it->v, it->reach };
			dump_ids.insert(dump_ids.end(), ids, ids + 8);
			dump_recs.insert(dump_recs.end(), d + o, d + o + FLOATS);
		}
	}
	records_written += n;
}

void BeltDrawNative::_compact(Kind *kind) {
	while (!kind->slots.empty() && kind->slots.back().it == nullptr) {
		kind->slots.pop_back();
	}
	int n = (int)kind->slots.size();
	if (n == 0) {
		kind->slots.clear();
		kind->fresh.clear();
		kind->free.clear();
		kind->emptied.clear();
		return;
	}
	if (kind->free.size() > 16 && kind->free.size() * 2 > (size_t)n) {
		std::vector<SlotRef> packed;
		for (const SlotRef &e : kind->slots) {
			if (e.it != nullptr) {
				int s = (int)packed.size();
				if (e.k == 0) {
					e.it->slot = s;
				} else {
					e.it->layers[e.k - 1] = s;
				}
				packed.push_back(e);
			}
		}
		kind->slots = packed;
		kind->fresh = packed;
		kind->free.clear();
		kind->emptied.clear();
		return;
	}
	if (!kind->free.empty()) {
		std::vector<int> keep;
		for (int i : kind->free) {
			if (i < n) {
				keep.push_back(i);
			}
		}
		kind->free = keep;
	}
}

// ---------------------------------------------------------------- the job

Dictionary BeltDrawNative::run_job(const Dictionary &ch, const Dictionary &params) {
	Dictionary res;
	if (sim == nullptr) {
		return res;
	}
	fold_tick = (double)params.get("fold", 0.0);
	lead = (double)params.get("lead", 2.0);
	now_msec = (i64)params.get("now_msec", 0);
	full = (bool)params.get("full", false);
	relook.clear();
	if (params.has("relook")) {
		PackedInt64Array rl = params["relook"];
		for (i64 i = 0; i < rl.size(); i++) {
			relook.insert(rl[i]);
		}
	}
	model_cap = (int)params.get("model_cap", -1);
	sim_cap = (int)params.get("sim_cap", model_cap);
	lat_cap_near = (bool)params.get("lat_cap_near", false);
	lat_limit_d2 = (double)params.get("lat_limit_d2", INFINITY);
	lod_split = (bool)params.get("lod_split", false);
	lod_anchor = (Vector3)params.get("lod_anchor", Vector3());
	lod_d1 = (double)params.get("lod_d1", INFINITY);
	lod_d2 = (double)params.get("lod_d2", INFINITY);
	lod_jit = (Vector2)params.get("lod_jit", Vector2());
	square = (Vector3)params.get("square", Vector3(0.0f, 0.0f, -1.0f));
	base = (double)params.get("base", -1.0);
	height = (double)params.get("height", 0.16);
	dumping = (bool)params.get("dump", false);
	coalesce = (bool)params.get("coalesce", true);
	early = (bool)params.get("early", true);
	early_stop = (bool)params.get("early_stop", true);
	drop_square = (bool)params.get("drop_square", true);
	hide_clear = (bool)params.get("hide_clear", true);
	view_cull = (bool)params.get("view_cull", true);
	tight_cull = (bool)params.get("tight_cull", true);
	lead_on = (bool)params.get("lead_on", true);
	split_glide = (bool)params.get("split_glide", true);
	gone_order = (bool)params.get("gone_order", true);
	pile_one = (bool)params.get("pile_one", true);
	dump_parks = (bool)params.get("dump_parks", true);
	view_all = (bool)params.get("view_all", true);
	view = (Rect2)params.get("view", Rect2());
	cam_led = (bool)params.get("cam_led", false);
	cam_pos = (Vector3)params.get("cam_pos", Vector3());
	cam_dir = (Vector3)params.get("cam_dir", Vector3(0.0f, 0.0f, -1.0f));
	cam_planes.clear();
	Array cpl = params.get("cam_planes", Array());
	for (int i = 0; i < cpl.size(); i++) {
		cam_planes.push_back((Plane)cpl[i]);
	}
	later_tick = (bool)params.get("later_tick", true);
	park_lat = (bool)params.get("park_lat", false);
	turn_id = (bool)params.get("turn_id", false);
	ask_mode = (int)params.get("ask", 0);
	ask_near = (bool)params.get("ask_near", true);
	lat_no_bre = (bool)params.get("lat_no_bre", true);
	anti_blink = (bool)params.get("anti_blink", true);
	if (params.has("ask_starving_splitters")) {
		ask_starving_splitters = (bool)params["ask_starving_splitters"];
	}
	if (params.has("sim_no_bre")) {
		sim_no_bre = (bool)params["sim_no_bre"];
	}
	if (params.has("cap_fast")) {
		cap_fast = (bool)params["cap_fast"];
	}
	sim_packed_param.clear();
	if (sim_no_bre && params.has("sim_packed_lanes")) {
		PackedInt64Array sp = params["sim_packed_lanes"];
		for (int64_t j = 0; j < sp.size(); j++) {
			sim_packed_param.insert(sp[j]);
		}
	}
	if (params.has("cut_guard")) {
		cut_guard = (bool)params["cut_guard"];
	}
	removed_now = (bool)params.get("removed_now", true);
	set_walk_handover((bool)params.get("walk_handover", walk_handover));
	std::vector<i64> loaded_param;
	if (walk_handover && params.has("loaded_lanes")) {
		PackedInt64Array ll = params["loaded_lanes"];
		loaded_param.reserve((size_t)ll.size());
		for (int64_t j = 0; j < ll.size(); j++) {
			i64 lk = ll[j];
			fresh_lanes.insert(lk);
			loaded_param.push_back(lk);
		}
	}
	drop_glide = (bool)params.get("drop_glide", true);
	side_glide = (bool)params.get("side_glide", true);
	side_glide_quick = (bool)params.get("side_glide_quick", false);
	side_glide_len = clampd((double)params.get("side_glide_len", 3.0), 0.5, 8.0);
	ease_on = (bool)params.get("verify_ease", false);
	ease_rate = clampd((double)params.get("ease_rate", 2.0), 0.25, 8.0);
	ease_max = clampd((double)params.get("ease_max", 384.0), 0.0, 4096.0);
	keep_on = (bool)params.get("verify_keep", false);
	keep_ticks = (int)clampd((double)params.get("keep_ticks", 12), 0.0, 600.0);
	if (!keep_on && vkept.size() > 0) {
		for (Item *it : vkept.key_list()) {
			vkept.erase(it);
			it->vkeep = false;
			_remove(it->uid);
		}
	}
	drop_handoffs.clear();
	if (drop_glide && params.has("drop_handoff_uid") && params.has("drop_handoff_tick")) {
		PackedInt64Array dhu = params["drop_handoff_uid"];
		PackedInt64Array dht = params["drop_handoff_tick"];
		int64_t dn = std::min(dhu.size(), dht.size());
		for (int64_t j = 0; j < dn; j++) {
			drop_handoffs[dhu[j]] = dht[j];
		}
	}
	if (params.has("drop_cancel_uid")) {
		PackedInt64Array dcu = params["drop_cancel_uid"];
		for (int64_t j = 0; j < dcu.size(); j++) {
			i64 uid = dcu[j];
			drop_handoffs.erase(uid);
			Item **pit = items.get(uid);
			if (pit != nullptr && (*pit)->show_at >= 0.0) {
				(*pit)->show_at = -1.0;
				_mark(*pit);
			}
		}
	}
	rm_set.clear();
	brm_gone.clear();
	if (removed_now) {
		PackedInt64Array rmk = params.get("rm_keys", PackedInt64Array());
		for (i64 i = 0; i < rmk.size(); i++) {
			rm_set.insert(rmk[i]);
		}
		if (ch.has("brm_gone")) {
			PackedInt64Array bg = ch["brm_gone"];
			for (i64 i = 0; i < bg.size(); i++) {
				brm_gone.insert(bg[i]);
			}
		}
	}
	// The kinds' looks and the far icons' chunks are given only when they changed (belt_items.gd, A4):
	// otherwise those of the last job stand.
	known_given = params.has("known");
	if (params.has("known")) {
		known.clear();
		Dictionary kn = params["known"];
		Array kk = kn.keys();
		for (int i = 0; i < kk.size(); i++) {
			Array look = kn[kk[i]];
			Look l;
			if (look.size() >= 2) {
				l.lift = (Vector3)look[0];
				l.turns = (bool)look[1];
				l.pile = look.size() > 2 ? (double)look[2] : 0.07;
				l.variants = look.size() > 3 ? (i64)look[3] : 0;
				known[(i64)kk[i]] = l;
			}
		}
	}
	far_hold = (bool)params.get("far_hold", false);
	band_sweep = (bool)params.get("band_sweep", false);
	far_tiles.clear();
	far_tiles_known.clear();
	if (far_hold) {
		Dictionary ft = params.get("far_tiles", Dictionary());
		Array fk = ft.keys();
		for (int i = 0; i < fk.size(); i++) {
			Vector2i c = fk[i];
			far_tiles_known.insert(_chunk_key(c.x, c.y));
			PackedInt64Array tl = ft[fk[i]];
			for (int j = 0; j < tl.size(); j++) {
				far_tiles.insert(tl[j]);
			}
		}
	}
	if (params.has("far_built")) {
		far_built.clear();
		Variant fb = params["far_built"];
		far_given = fb.get_type() == Variant::DICTIONARY;
		if (far_given) {
			Dictionary fbd = fb;
			Array fk = fbd.keys();
			for (int i = 0; i < fk.size(); i++) {
				Vector2i c = fk[i];
				far_built.insert(_chunk_key(c.x, c.y));
			}
		}
	}
	written = Array();
	unknown = Array();
	records_written = changes = coalesced = early_n = early_stop_n = renewed = gone_n = parked = unparked = 0;
	early_tries = ask_view = ask_lat = ask_out = ask_held = lat_parks = lat_unparks = drained = 0;
	ask_far = ask_far_held = 0;
	resend.clear();
	paths = Ref<Image>();
	dump_ids.clear();
	dump_recs.clear();
	dump_gone.clear();

	i64 ta = now_us();
	// (A lane set or dropped, links worked out since the last job or about to be: next_of may answer
	// otherwise, which the lattice's lanes ahead and the waiting changes' early takes read.)
	graph_now = lanes_moved || sim->get_links_ver() != links_seen || sim->links_pending();
	lanes_moved = false;
	bool view_moved = _set_view();
	PackedInt64Array lat_add = params.get("lat_add", PackedInt64Array());
	PackedInt64Array lat_del = params.get("lat_del", PackedInt64Array());
	_relattice(lat_add, lat_del, graph_now);
	_apply_changes(ch);
	for (i64 lk : loaded_param) {
		snapped_lanes.insert(lk);
		fresh_lanes.erase(lk);
	}
	for (i64 lk : ch_applied_lanes) {
		snapped_lanes.insert(lk);
		fresh_lanes.erase(lk);
	}
	if (walk_handover && sim != nullptr && !fresh_lanes.empty()) {
		std::vector<i64> done_sim;
		for (i64 lk : fresh_lanes) {
			if (sim->has_snapshot(lk)) {
				done_sim.push_back(lk);
			}
		}
		for (i64 lk : done_sim) {
			snapped_lanes.insert(lk);
			fresh_lanes.erase(lk);
		}
	}
	_brm_cleanup();
	// (--inserter-handoff) belt_items.gd Job._hands: an item a take still to come was guessed to take (peek)
	// and a taken item's record hide on the take's tick; a guess the take didn't make is shown again.
	// (Only a take after the drawn tick hides a record: belt_items.gd Job._hands.)
	i64 h_now = (i64)std::floor(fold_tick);
	// (--pickup-hide-now) F's takes (`pku`, the game's unique ids) hide from now, before the peeks: belt_items.gd
	// Job._hands.
	if (ch.has("now_uid")) {
		PackedInt64Array nu = ch["now_uid"];
		for (int64_t j = 0; j < nu.size(); j++) {
			Item **nit = items.get(nu[j]);
			if (nit != nullptr && (double)h_now > base && ((*nit)->hide_at < 0.0 || (*nit)->hide_at > (double)h_now)) {
				(*nit)->hide_at = (double)h_now;
				_mark(*nit);
			}
		}
	}
	if (ch.has("peek_uid")) {
		PackedInt64Array pu = ch["peek_uid"];
		PackedInt64Array pt = ch["peek_tick"];
		PackedInt64Array pi = ch["peek_ins"];
		for (int64_t j = 0; j < pu.size(); j++) {
			Item **pit = items.get(pu[j]);
			if (pit != nullptr && (*pit)->hide_at < 0.0 && pt[j] > h_now) {
				(*pit)->hide_at = (double)pt[j];
				_mark(*pit);
			}
			peeks[std::make_pair(pi[j], pt[j])].push_back(pu[j]);
		}
	}
	if (ch.has("hand_uid")) {
		PackedInt64Array hu = ch["hand_uid"];
		PackedInt64Array ht = ch["hand_tick"];
		PackedInt64Array hi = ch["hand_ins"];
		PackedInt32Array hw = ch["hand_why"];
		for (int64_t j = 0; j < hu.size(); j++) {
			if (hw[j] != 0 || ht[j] <= h_now) {
				continue;
			}
			Item **pit = items.get(hu[j]);
			if (pit != nullptr && (*pit)->hide_at < 0.0) {
				(*pit)->hide_at = (double)ht[j];
				_mark(*pit);
			} else if (pit != nullptr && (*pit)->vkeep && (double)ht[j] < (*pit)->hide_at) {
				(*pit)->hide_at = (double)ht[j];  // (--belt-verify-keep: a hand took it: gone as it closes)
				_mark(*pit);
			}
		}
		if (!peeks.empty()) {
			// (In the order the hand records came, as belt_items.gd's Dictionary.)
			std::vector<std::pair<i64, i64>> order;
			std::map<std::pair<i64, i64>, std::vector<i64>> taken;
			for (int64_t j = 0; j < hu.size(); j++) {
				auto pk = std::make_pair(hi[j], ht[j]);
				if (peeks.count(pk)) {
					if (!taken.count(pk)) {
						order.push_back(pk);
					}
					std::vector<i64> &t = taken[pk];
					if (hw[j] == 0) {
						t.push_back(hu[j]);
					}
				}
			}
			for (const auto &pk : order) {
				const std::vector<i64> &got = taken[pk];
				for (i64 p : peeks[pk]) {
					if (std::find(got.begin(), got.end(), p) == got.end()) {
						Item **wit = items.get(p);
						if (wit != nullptr && (*wit)->hide_at == (double)pk.second) {
							(*wit)->hide_at = -1.0;
							_mark(*wit);
						}
					}
				}
				peeks.erase(pk);
			}
			if (peeks.size() > 512) {
				i64 old = h_now - 600;
				for (auto it = peeks.begin(); it != peeks.end();) {
					if (it->first.second < old) {
						it = peeks.erase(it);
					} else {
						++it;
					}
				}
			}
		}
	}
	if (view_moved) {
		_replan_parked();
	}
	i64 tr = now_us();
	_renew();
	i64 tk = now_us();
	_keep_or_drop();
	_vkeep_sweep();
	i64 cap_us = 0;
	bool d1_changed = !(lod_d1 == capped_d1 || (!std::isfinite(lod_d1) && !std::isfinite(capped_d1)));
	bool d2_changed = !(lod_d2 == capped_d2 || (!std::isfinite(lod_d2) && !std::isfinite(capped_d2)));
	bool lod_moved = lod_split != capped_lod_split || d1_changed || d2_changed
			|| (lod_split && (!std::isfinite(capped_lod_anchor.x) || (double)lod_anchor.distance_squared_to(capped_lod_anchor) > 16.0));
	if (known_given || model_cap != capped_at || sim_cap != capped_sim_cap || lod_moved
			|| (model_cap >= 0 && (square != capped_square || cap_jobs >= CAP_EVERY || _cam_moved()))) {
		capped_square = square;
		capped_at = model_cap;
		capped_sim_cap = sim_cap;
		capped_cam = cam_led;
		capped_cam_pos = cam_pos;
		capped_cam_dir = cam_dir;
		capped_lod_split = lod_split;
		capped_d1 = lod_d1;
		capped_d2 = lod_d2;
		if (lod_moved) {
			capped_lod_anchor = lod_anchor;
		}
		cap_jobs = 0;
		i64 tc = now_us();
		_cap_models();
		cap_us = now_us() - tc;
	}
	cap_jobs++;
	if (band_sweep && lod_split && model_cap != 0) {
		_sweep_bands();
	}
	i64 tw = now_us();
	_write();
	i64 te = now_us();
	dropped.clear();
	dropped_meta.clear();
	dropped_arcs.clear();
	links_seen = sim->get_links_ver();
	if (jobs_n++ % GAUGE_EVERY == 0) {
		_gauges();
	}

	// Positions of the watched items (position_of).
	Dictionary positions;
	bool watch_all = (bool)params.get("watch_all", false);
	Array watch = params.get("watch", Array());
	std::vector<i64> wl;
	if (watch_all) {
		wl = items.key_list();
	} else {
		for (int i = 0; i < watch.size(); i++) {
			wl.push_back((i64)watch[i]);
		}
	}
	i64 now_t = (i64)std::floor(fold_tick);
	for (i64 uid : wl) {
		Item **pit = items.get(uid);
		if (pit == nullptr) {
			continue;
		}
		Item *it = *pit;
		Array p;
		if (it->lat) {
			// (Parked on the lattice's lanes: no record; where its motion has it, in a straight line.)
			i64 d = (it->v > 0 && now_t > it->t0) ? std::min<i64>(it->v * (now_t - it->t0), it->reach) : 0;
			Vector2i a = d > 0 ? _advance(it->lane, it->pos, d) : Vector2i((int32_t)it->lane, (int32_t)it->pos);
			Vector4 q = _point(a.x, a.y);
			Vector3 from(q.x, q.y, q.z);
			Vector3 step;
			double t_to = (double)now_t;
			if (it->v > 0 && it->reach > d) {
				Vector2i b = _advance(it->lane, it->pos, it->reach);
				Vector4 r = _point(b.x, b.y);
				step = Vector3(r.x, r.y, r.z) - from;
				t_to = (double)it->t0 + (double)it->reach / (double)it->v;
			}
			p.push_back(from);
			p.push_back(step);
			p.push_back(PackedFloat32Array());
			p.push_back((double)now_t);
			p.push_back(t_to);
			p.push_back(false);
		} else {
			p.push_back(it->from);
			p.push_back(it->step);
			p.push_back(to_packed<PackedFloat32Array>(it->path));
			p.push_back(it->t_from);
			p.push_back(it->t_to);
			p.push_back(it->hidden);
		}
		positions[uid] = p;
	}
	Dictionary hc;
	for (i64 k : held_chunks) {
		hc[Vector2i((int32_t)(k >> 32), (int32_t)(k & 0xffffffff))] = true;
	}
	res["apply_usec"] = tr - ta;
	res["renew_usec"] = tk - tr;
	res["cap_usec"] = cap_us;
	res["write_usec"] = te - tw;
	res["written"] = written;
	res["unknown"] = unknown;
	res["records_written"] = records_written;
	res["changes"] = changes;
	res["coalesced"] = coalesced;
	res["early"] = early_n;
	res["early_stop"] = early_stop_n;
	res["renewed"] = renewed;
	res["gone_n"] = gone_n;
	res["parked"] = parked;
	res["unparked"] = unparked;
	res["resend"] = to_packed<PackedInt64Array>(resend);
	res["positions"] = positions;
	res["held_chunks"] = hc;
	Dictionary kc;
	for (i64 k : kept_chunks) {
		kc[Vector2i((int32_t)(k >> 32), (int32_t)(k & 0xffffffff))] = true;
	}
	res["kept_chunks"] = kc;
	res["count"] = (i64)items.size();
	res["kept"] = (i64)kept.size();
	res["later"] = later_n;
	res["lanes"] = (i64)lanes.size();
	// (Counters, belt_items.gd stats: join.belt_stats.)
	res["early_tries"] = early_tries;
	res["drained"] = drained;
	res["waiting"] = later_tick ? (i64)waiting.size() : (i64)-1;
	res["ask_view"] = ask_view;
	res["ask_lat"] = ask_lat;
	res["ask_out"] = ask_out;
	res["ask_held"] = ask_held;
	if (sim != nullptr && sim->window_on()) {
		res["ask_far"] = ask_far;  // (W5b; only while the draw window is on: the result as before otherwise)
		res["ask_far_held"] = ask_far_held;
	}
	res["lat_parks"] = lat_parks;
	res["lat_unparks"] = lat_unparks;
	res["lat_lanes"] = (i64)lat.size();
	res["slots"] = g_slots;
	res["slots_hidden"] = g_hidden;
	res["parked_view"] = g_parked_view;
	res["parked_lat"] = g_parked_lat;
	res["sim_3d"] = sim_3d;
	res["sim_eligible"] = sim_eligible;
	res["capped_lod_anchor"] = capped_lod_anchor;
	if (sim_d2_dirty) {
		sim_d2_dirty = false;
		res["sim_d2"] = to_packed<PackedFloat32Array>(sim_cap_d2);
	}
	if (paths.is_valid()) {
		res["paths"] = paths;
		if (dumping) {
			res["path_tex"] = to_packed<PackedFloat32Array>(path_tex);
		}
	}
	res["pages"] = records.take_pages();
	if (dumping) {
		res["dump_ids"] = to_packed<PackedInt64Array>(dump_ids);
		res["dump_recs"] = to_packed<PackedFloat32Array>(dump_recs);
		res["dump_gone"] = to_packed<PackedInt64Array>(dump_gone);
	}
	return res;
}

// belt_items.gd drawn(): what the shaders draw for a kind at the drawn clock `t` (from `base`).
Array BeltDrawNative::drawn(i64 key, double t) {
	Array out;
	Kind *kind = _kind_of(key);
	if (kind == nullptr || kind->base < 0) {
		return out;
	}
	const float *d = records.data.data();
	for (size_t slot = 0; slot < kind->slots.size(); slot++) {
		size_t o = ((size_t)kind->base + slot) * FLOATS;
		double k = d[o + 13];
		double lift_k = 0.0;
		float own_c = 0.0f;
		if (k > 0.5) {
			lift_k = (double)d[o + 14] * k;
			own_c = d[o + 8];
			o += (size_t)((i64)(int)d[o + 12] * FLOATS);
		}
		float code = d[o + 11];
		if (code < -0.5f) {
			out.push_back(Variant());
			continue;
		}
		double g = d[o + 7] > d[o + 3] ? clampd((t - (double)d[o + 3]) / ((double)d[o + 7] - (double)d[o + 3]), 0.0, 1.0) : 1.0;
		Vector3 at(d[o], d[o + 1], d[o + 2]);
		if (code < 0.5f) {
			at += Vector3(d[o + 4], d[o + 5], d[o + 6]) * (float)g;
		} else if (!path_tex.empty()) {
			int c = (int)((double)code + 0.5) - 1;
			int first = c / 64;
			int pieces = c - first * 64 + 1;
			double f = clampd(g, 0.0, 1.0) * pieces;
			int i = std::min((int)f, pieces - 1);
			size_t a = ((size_t)first + i) * 4;
			if (a + 8 > path_tex.size()) {
				out.push_back(Variant());
				continue;
			}
			double u = f - i;
			double px = lerpd(path_tex[a], path_tex[a + 4], u);
			double py = lerpd(path_tex[a + 1], path_tex[a + 5], u);
			double pz = lerpd(path_tex[a + 2], path_tex[a + 6], u);
			double pw = lerpd(path_tex[a + 3], path_tex[a + 7], u);
			if (pw < 0.5) {
				out.push_back(Variant());
				continue;
			}
			at += Vector3((float)px, (float)py, (float)pz);
		}
		Array e;
		e.push_back(at + Vector3(0.0f, (float)((double)d[o + 10] + lift_k), 0.0f));
		e.push_back(k > 0.5 ? own_c : d[o + 8]);
		out.push_back(e);
	}
	return out;
}

Dictionary BeltDrawNative::stats() const {
	Dictionary d;
	d["items"] = (i64)items.size();
	d["kinds"] = (i64)kinds.size();
	d["lanes"] = (i64)lanes.size();
	d["pages"] = records.pages;
	d["path_top"] = path_top;
	d["renewing"] = (i64)renewing.size();
	d["later"] = later_n;
	d["kept"] = (i64)kept.size();
	d["lat_items"] = (i64)lat_items.size();
	d["eases"] = eases;
	d["ease_snaps"] = ease_snaps;
	d["ease_holds"] = ease_holds;
	d["keeps"] = keeps;
	d["keeps_back"] = keeps_back;
	d["keeps_expired"] = keeps_expired;
	d["vkept"] = (i64)vkept.size();
	return d;
}

// The counters that walk every slot and item (slots in use and those on lattice lanes all along, which the
// mask hides; parked items by why), every GAUGE_EVERY jobs.
void BeltDrawNative::_gauges() {
	if (lat_ahead_dirty) {
		_lat_ahead();
	}
	g_slots = 0;
	g_hidden = 0;
	for (Kind *kind : kinds.val_list()) {
		for (const SlotRef &e : kind->slots) {
			if (e.it == nullptr || e.k != 0) {
				continue;
			}
			i64 n = 1 + (i64)e.it->layers.size();
			g_slots += n;
			if (!lat_ahead.empty() && _on_lat(e.it->lane, e.it->pos, e.it->v > 0 ? e.it->reach : 0)) {
				g_hidden += n;
			}
		}
	}
	g_parked_view = 0;
	g_parked_lat = 0;
	for (size_t i = 0; i < items.vals.size(); i++) {
		if (items.live[i] && items.vals[i]->parked) {
			if (items.vals[i]->lat) {
				g_parked_lat++;
			} else {
				g_parked_view++;
			}
		}
	}
}

void BeltDrawNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_sim", "sim"), &BeltDrawNative::set_sim);
	ClassDB::bind_method(D_METHOD("set_item_max_yaw", "yaw"), &BeltDrawNative::set_item_max_yaw);
	ClassDB::bind_method(D_METHOD("set_band_hyst", "hyst"), &BeltDrawNative::set_band_hyst);
	ClassDB::bind_method(D_METHOD("get_band_hyst"), &BeltDrawNative::get_band_hyst);
	ClassDB::bind_method(D_METHOD("set_small_pages", "on"), &BeltDrawNative::set_small_pages);
	ClassDB::bind_method(D_METHOD("set_curve_blend", "blend"), &BeltDrawNative::set_curve_blend);
	ClassDB::bind_method(D_METHOD("get_curve_blend"), &BeltDrawNative::get_curve_blend);
	ClassDB::bind_method(D_METHOD("set_ask_starving_splitters", "on"), &BeltDrawNative::set_ask_starving_splitters);
	ClassDB::bind_method(D_METHOD("get_ask_starving_splitters"), &BeltDrawNative::get_ask_starving_splitters);
	ClassDB::bind_method(D_METHOD("set_sim_no_bre", "on"), &BeltDrawNative::set_sim_no_bre);
	ClassDB::bind_method(D_METHOD("get_sim_no_bre"), &BeltDrawNative::get_sim_no_bre);
	ClassDB::bind_method(D_METHOD("set_cap_fast", "on"), &BeltDrawNative::set_cap_fast);
	ClassDB::bind_method(D_METHOD("get_cap_fast"), &BeltDrawNative::get_cap_fast);
	ClassDB::bind_method(D_METHOD("set_cut_guard", "on"), &BeltDrawNative::set_cut_guard);
	ClassDB::bind_method(D_METHOD("get_cut_guard"), &BeltDrawNative::get_cut_guard);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "ask_starving_splitters"), "set_ask_starving_splitters", "get_ask_starving_splitters");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "sim_no_bre"), "set_sim_no_bre", "get_sim_no_bre");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "cap_fast"), "set_cap_fast", "get_cap_fast");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "cut_guard"), "set_cut_guard", "get_cut_guard");
	ClassDB::bind_method(D_METHOD("set_walk_handover", "v"), &BeltDrawNative::set_walk_handover);
	ClassDB::bind_method(D_METHOD("get_walk_handover"), &BeltDrawNative::get_walk_handover);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "walk_handover"), "set_walk_handover", "get_walk_handover");
	ClassDB::bind_method(D_METHOD("lane_point", "key", "pos"), &BeltDrawNative::lane_point);
	ClassDB::bind_method(D_METHOD("set_lane", "key", "meta"), &BeltDrawNative::set_lane);
	ClassDB::bind_method(D_METHOD("drop_lane", "key"), &BeltDrawNative::drop_lane);
	ClassDB::bind_method(D_METHOD("run_job", "changes", "params"), &BeltDrawNative::run_job);
	ClassDB::bind_method(D_METHOD("drawn", "key", "t"), &BeltDrawNative::drawn);
	ClassDB::bind_method(D_METHOD("has_item", "uid"), &BeltDrawNative::has_item);
	ClassDB::bind_method(D_METHOD("has_relook"), &BeltDrawNative::has_relook);
	ClassDB::bind_method(D_METHOD("key_of", "uid"), &BeltDrawNative::key_of);
	ClassDB::bind_method(D_METHOD("hide_of", "uid"), &BeltDrawNative::hide_of);
	ClassDB::bind_method(D_METHOD("show_of", "uid"), &BeltDrawNative::show_of);
	ClassDB::bind_method(D_METHOD("stats"), &BeltDrawNative::stats);
}
