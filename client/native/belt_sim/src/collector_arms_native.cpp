// SPDX-License-Identifier: GPL-3.0-or-later
// CollectorArmsNative: see collector_arms_native.h.

#include "collector_arms_native.h"
#include "dict_set.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/core/object.hpp>

#include <algorithm>
#include <cmath>
#include <limits>
#include <unordered_set>

using namespace godot;

namespace {

constexpr double CATCH_RADIUS = 7.5; // tiles, collection_radius
constexpr float CATCH_OFFSET = 5.0f; // in front of the collector
constexpr double HEAD_RADIUS = 0.6; // the head grabs a chunk this close (head_collection_radius)
constexpr double CATCH_UP = 2.0; // how much faster an arm turns to a chunk the game says it caught
constexpr double RELEASE_AFTER = 0.5; // seconds a chunk may stay listed after its grab before it counts as missed
// Where the head rests and the links are stowed in the model (tools/models/space_platform.py).
const Vector3 HEAD_REST(0.02f, 1.15f, -1.5f);
const Vector3 AHEAD(0.0f, 0.0f, -1.0f);
constexpr double LINK_PITCH = 0.45; // a link's length along the chain
constexpr double LINK_STRETCH = 1.6; // links stretch this much at most before gaps open between them
constexpr int LINKS = 24;
constexpr real_t HELD_OFFSET = 0.6f; // a held chunk's middle is this far ahead of the head (Factorio's held_items_offset)
constexpr double CLAW_OPEN = 0.75; // radians each finger turns out, fully open
// Slots: 0 the head, 1 and 2 the fingers, from 3 the links.
constexpr int SLOT_HEAD = 0;
constexpr int SLOT_CLAW_L = 1;
constexpr int SLOT_CLAW_R = 2;
constexpr int SLOT_LINK = 3;
constexpr int STRIDE = 16;

inline double clamp01(double v) {
	return v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v);
}

inline double toward(double from, double to, double delta) {
	double d = to - from;
	return std::abs(d) <= delta ? to : from + (d > 0.0 ? delta : -delta);
}

inline Vector3 toward(const Vector3 &from, const Vector3 &to, real_t delta) {
	Vector3 d = to - from;
	real_t len = d.length();
	return len <= delta || len < static_cast<real_t>(CMP_EPSILON) ? to : from + d / len * delta;
}

inline Basis facing(const Vector3 &dir) {
	if (dir.length() < 0.001f) {
		return Basis();
	}
	Vector3 d = dir.normalized();
	return Basis::looking_at(d, std::abs(d.y) < 0.99f ? Vector3(0.0f, 1.0f, 0.0f) : Vector3(0.0f, 0.0f, 1.0f));
}

inline Vector3 bezier(const Vector3 &p0, const Vector3 &p1, const Vector3 &p2, const Vector3 &p3, real_t t) {
	real_t u = 1.0f - t;
	return p0 * (u * u * u) + p1 * (3.0f * u * u * t) + p2 * (3.0f * u * t * t) + p3 * (t * t * t);
}

inline Vector3 bezier_tangent(const Vector3 &p0, const Vector3 &p1, const Vector3 &p2, const Vector3 &p3, real_t t) {
	real_t u = 1.0f - t;
	Vector3 d = (p1 - p0) * (3.0f * u * u) + (p2 - p1) * (6.0f * u * t) + (p3 - p2) * (3.0f * t * t);
	return d.length() > 0.0001f ? d : p3 - p0;
}

inline void write_xform(float *dst, const Transform3D &t) {
	for (int r = 0; r < 3; r++) {
		dst[r * 4 + 0] = t.basis.rows[r].x;
		dst[r * 4 + 1] = t.basis.rows[r].y;
		dst[r * 4 + 2] = t.basis.rows[r].z;
		dst[r * 4 + 3] = t.origin[r];
	}
}

inline void write_custom(float *dst, const Color &c) {
	dst[12] = c.r;
	dst[13] = c.g;
	dst[14] = c.b;
	dst[15] = c.a;
}

inline Vector2 flat(const Vector3 &v) {
	return Vector2(v.x, v.z);
}

const Transform3D NOTHING(Basis(0, 0, 0, 0, 0, 0, 0, 0, 0), Vector3());

} // namespace

// --- CollectorPartsNative ------------------------------------------------------------------------

void CollectorPartsNative::setup(const Ref<MultiMesh> &p_mm, const Array &p_drawn, int p_slot, int p_extra,
		const Transform3D &p_pivot, const PackedInt64Array &p_units, const Array &p_bases, const PackedColorArray &p_customs) {
	mm_ = p_mm;
	drawn_ = p_drawn;
	slot_ = p_slot;
	extra_ = p_extra;
	pivot_ = p_pivot;
	pivot_inv_ = p_pivot.affine_inverse();
	const size_t n = static_cast<size_t>(std::min(p_units.size(), p_bases.size()));
	units_.assign(p_units.ptr(), p_units.ptr() + n);
	bases_.resize(n);
	customs_.assign(n, Color(0, 0, 0, 1));
	for (size_t i = 0; i < n; i++) {
		bases_[i] = p_bases[static_cast<int64_t>(i)];
		if (static_cast<int64_t>(i) < p_customs.size()) {
			customs_[i] = p_customs[static_cast<int64_t>(i)];
		}
	}
	shown_.assign(n, NOTHING);
	seen_.assign(n, 0);
	drawn_.resize(static_cast<int64_t>(n));
	for (size_t i = 0; i < n; i++) {
		drawn_[static_cast<int64_t>(i)] = NOTHING;
	}
	at_.assign(n, -1);
	rev_ = 0;
	whole_ = mm_.is_valid() && mm_->get_transform_format() == MultiMesh::TRANSFORM_3D && mm_->is_using_custom_data() &&
			!mm_->is_using_colors() && mm_->get_instance_count() == static_cast<int>(n);
	if (whole_) {
		buf_.resize(static_cast<int64_t>(n) * STRIDE);
		float *dst = buf_.ptrw();
		for (size_t i = 0; i < n; i++) {
			write_xform(dst + i * STRIDE, NOTHING);
			write_custom(dst + i * STRIDE, customs_[i]);
		}
	}
}

void CollectorPartsNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup", "mm", "drawn", "slot", "extra", "pivot", "units", "bases", "customs"), &CollectorPartsNative::setup);
}

// --- what the bridge tells -----------------------------------------------------------------------

int CollectorArmsNative::name_id(const String &p_name) {
	for (size_t i = 0; i < names_.size(); i++) {
		if (names_[i] == p_name) {
			return static_cast<int>(i);
		}
	}
	names_.push_back(p_name);
	return static_cast<int>(names_.size()) - 1;
}

CollectorArmsNative::Collector &CollectorArmsNative::collector(int64_t p_unit, int *r_at) {
	auto it = by_unit_.find(p_unit);
	int at = 0;
	if (it != by_unit_.end()) {
		at = it->second;
	} else {
		if (!free_.empty()) {
			at = free_.back();
			free_.pop_back();
			collectors_[at] = Collector();
		} else {
			at = static_cast<int>(collectors_.size());
			collectors_.emplace_back();
		}
		collectors_[at].unit = p_unit;
		collectors_[at].used = true;
		by_unit_[p_unit] = at;
		rev_++;
	}
	if (r_at != nullptr) {
		*r_at = at;
	}
	return collectors_[at];
}

void CollectorArmsNative::set_collector(int64_t p_unit, int p_arms, double p_speed, bool p_moving, bool p_folded,
		const PackedStringArray &p_filters) {
	Collector &c = collector(p_unit);
	c.arms = std::max(1, p_arms);
	c.speed = p_speed;
	c.moving = p_moving;
	c.folded = p_folded;
	c.known = true;
	c.filters.clear();
	for (int64_t i = 0; i < p_filters.size(); i++) {
		c.filters.push_back(name_id(p_filters[i]));
	}
}

void CollectorArmsNative::remove(int p_at) {
	Collector &c = collectors_[p_at];
	for (Arm &a : c.list) {
		unhold(a);
	}
	// (Told to be drawn from the next frame on, but there is nothing left to draw.)
	for (Extra &e : extras_) {
		e.next.erase(std::remove_if(e.next.begin(), e.next.end(), [p_at](const ExtraItem &x) { return x.collector == p_at; }), e.next.end());
	}
	by_unit_.erase(c.unit);
	c = Collector();
	free_.push_back(p_at);
	rev_++;
}

// Drops the collectors the bridge described before and no longer does; returns them.
PackedInt64Array CollectorArmsNative::forget_others(const PackedInt64Array &p_units) {
	std::unordered_set<int64_t> keep(p_units.ptr(), p_units.ptr() + p_units.size());
	PackedInt64Array gone;
	for (size_t i = 0; i < collectors_.size(); i++) {
		if (collectors_[i].used && collectors_[i].known && keep.count(collectors_[i].unit) == 0) {
			gone.push_back(collectors_[i].unit);
			remove(static_cast<int>(i));
		}
	}
	return gone;
}

void CollectorArmsNative::reset() {
	collectors_.clear();
	free_.clear();
	by_unit_.clear();
	stepped_.clear();
	rev_++;
	for (Extra &e : extras_) {
		e.next.clear();
		e.shown.clear();
		e.seen.clear();
		e.xforms.clear();
		if (e.mm.is_valid()) {
			e.mm->set_visible_instance_count(0);
		}
	}
	rocks_.clear();
	rocks_stale_ = true;
	chunks_ = Array();
}

// `g`: the game took chunk `p_name` at `p_at` for this collector. An arm already there (holding it or about to) carries
// on; otherwise the nearest free arm turns to it.
void CollectorArmsNative::caught(int64_t p_unit, const String &p_name, const Vector2 &p_at) {
	auto it = by_unit_.find(p_unit);
	if (it == by_unit_.end() || collectors_[it->second].list.empty()) {
		return;
	}
	Collector &c = collectors_[it->second];
	const Vector3 at3 = up_there(p_at);
	for (Arm &a : c.list) {
		if (a.state == BACK && a.carry == p_name &&
				a.carry_from.distance_to(p_at) < 2.0 + static_cast<double>(a.carry_vel.length()) * (time_ - a.carry_at)) {
			return;
		}
		if (a.state == REACH && !a.has_fixed && a.has_target && String(a.target["name"]) == p_name &&
				flat(goal_of(a)).distance_to(p_at) < 2.0f) {
			return;
		}
	}
	Arm *best = nullptr;
	for (Arm &a : c.list) {
		if (a.state == IDLE || (a.state == REACH && !a.has_fixed)) {
			if (best == nullptr || a.head.distance_to(at3) < best->head.distance_to(at3)) {
				best = &a;
			}
		}
	}
	if (best == nullptr) {
		return;
	}
	unhold(*best);
	best->has_fixed = true;
	best->fixed_at = p_at;
	best->fixed_name = p_name;
	best->state = REACH;
	// The chunk itself is gone from the game, so it is drawn in the open claw until it closes.
	best->fixed_phase = hide_near(p_name, p_at);
}

double CollectorArmsNative::hide_near(const String &p_name, const Vector2 &p_at) {
	const real_t dt = static_cast<real_t>(since_chunks());
	double phase = 0.0;
	for (int64_t i = 0; i < chunks_.size(); i++) {
		Dictionary ch = chunks_[i];
		if (String(ch["name"]) == p_name &&
				(static_cast<Vector2>(ch["position"]) + static_cast<Vector2>(ch["velocity"]) * dt).distance_to(p_at) < 1.0f) {
			ch["held"] = true;
			phase = static_cast<double>(ch.get("phase", 0.0));
			rocks_stale_ = true;
		}
	}
	return phase;
}

// --- asteroid chunks -----------------------------------------------------------------------------

void CollectorArmsNative::set_clock(double p_time, int64_t p_msec) {
	time_ = p_time;
	now_msec_ = p_msec;
}

double CollectorArmsNative::since_chunks() const {
	return rocks_msec_ < 0 ? 0.0 : static_cast<double>(now_msec_ - rocks_msec_) / 1000.0;
}

// The list as it is now, without a word that it changed (chunks_changed): read again if it did.
void CollectorArmsNative::set_chunks(const Array &p_list, int64_t p_msec) {
	if (p_msec != rocks_msec_ || p_list.size() != static_cast<int64_t>(rocks_.size())) {
		rocks_stale_ = true;
	}
	chunks_ = p_list;
	rocks_msec_ = p_msec;
}

// Reads the chunks' dictionaries once for all the arms looking for one, on the first look after a change: rockets.gd
// corrects their velocities after the list arrives.
void CollectorArmsNative::read_rocks() {
	rocks_stale_ = false;
	rocks_.resize(static_cast<size_t>(chunks_.size()));
	for (size_t i = 0; i < rocks_.size(); i++) {
		Dictionary ch = chunks_[static_cast<int64_t>(i)];
		Rock &r = rocks_[i];
		r.name = name_id(ch["name"]);
		r.at = ch["position"];
		r.vel = ch["velocity"];
		r.taken = static_cast<bool>(ch.get("held", false)) || static_cast<bool>(ch.get("claimed", false));
	}
}

// A new chunk list: arms keep their chunks (found where they drifted to); a chunk an arm went for that is gone was caught
// (by this arm if its head was close) or is lost; one held too long while still listed wasn't caught after all.
void CollectorArmsNative::chunks_changed(const Array &p_list, int64_t p_msec) {
	const double gap = list_msec_ > 0 ? static_cast<double>(p_msec - list_msec_) / 1000.0 : 0.0;
	list_msec_ = p_msec;
	chunks_ = p_list;
	rocks_msec_ = p_msec;
	read_rocks();
	rocks_stale_ = true; // (their velocities are corrected after this)
	auto name_of = [this](const String &n) { return name_id(n); };
	for (Collector &c : collectors_) {
		for (Arm &a : c.list) {
			if (a.state == REACH && !a.has_fixed && a.has_target) {
				const Vector2 p = static_cast<Vector2>(a.target["position"]) + static_cast<Vector2>(a.target["velocity"]) * static_cast<real_t>(gap);
				const int name = name_of(a.target["name"]);
				int found = -1;
				for (size_t i = 0; i < rocks_.size() && found < 0; i++) {
					if (rocks_[i].name == name && rocks_[i].at.distance_to(p) < 0.5f) {
						found = static_cast<int>(i);
					}
				}
				if (found >= 0) {
					set_dict(a.target, chunks_[found]);
					a.target["claimed"] = true;
				} else if (a.head.distance_to(up_there(p)) < 3.0f) {
					a.has_fixed = true;
					a.fixed_at = p;
					a.fixed_name = a.target["name"];
					a.fixed_phase = static_cast<double>(a.target.get("phase", 0.0));
					a.has_target = false;
				} else {
					a.has_target = false;
					a.state = BACK;
				}
			} else if (a.state == BACK && !a.carry.is_empty() && a.carry_vel != Vector2()) {
				const Vector2 at = a.carry_from + a.carry_vel * static_cast<real_t>(time_ - a.carry_at);
				const int name = name_of(a.carry);
				for (size_t i = 0; i < rocks_.size(); i++) {
					if (rocks_[i].name == name && rocks_[i].at.distance_to(at) < 0.5f) {
						if (time_ - a.carry_at > RELEASE_AFTER) {
							a.carry = String(); // still floating there: the game didn't take it
						} else {
							Dictionary ch = chunks_[static_cast<int64_t>(i)];
							ch["held"] = true;
						}
						break;
					}
				}
			}
			if (!a.has_target && !a.target.is_empty()) {
				set_dict(a.target, Dictionary());
			}
		}
	}
}

// --- moving --------------------------------------------------------------------------------------

void CollectorArmsNative::tell(const Collector &c, int p_arm, Event p_event, const Vector3 &p_at) {
	events_.push_back(c.unit);
	events_.push_back(p_arm);
	events_.push_back(p_event);
	events_at_.push_back(p_at);
}

void CollectorArmsNative::step(Collector &c, double p_delta, const Dictionary &p_working) {
	const Vector3 rest = c.base.xform(HEAD_REST);
	while (static_cast<int>(c.list.size()) < c.arms) {
		Arm a;
		a.head = rest;
		a.tangent = c.base.basis.xform(AHEAD).normalized();
		c.list.push_back(a);
		tell(c, static_cast<int>(c.list.size()) - 1, NEW_ARM, rest);
	}
	const bool moving = c.known ? c.moving : static_cast<int64_t>(p_working.get(c.unit, 0)) == 1;
	const bool folding = c.folded && c.known;
	const double reach = c.speed * p_delta;
	for (int i = 0; i < static_cast<int>(c.list.size()); i++) {
		Arm &a = c.list[i];
		a.held_tangent = a.tangent;
		if (i >= c.arms) {
			a.head = rest;
			a.state = IDLE;
			pose(c, a);
			continue;
		}
		if (folding && a.state == REACH) {
			a.state = BACK; // turned off on its way out: back home empty
			a.has_target = false;
			set_dict(a.target, Dictionary());
		}
		if (moving && a.state == IDLE) {
			pick(c, i, rest);
		}
		if (moving && a.state == REACH) {
			const Vector3 goal = goal_of(a);
			a.head = toward(a.head, goal, static_cast<real_t>(reach * (a.has_fixed ? CATCH_UP : 1.0)));
			const double left = static_cast<double>(a.head.distance_to(goal));
			a.open = toward(a.open, 1.0, p_delta * 3.0);
			if (left <= HEAD_RADIUS * 0.5 || (!a.has_fixed && left <= HEAD_RADIUS)) {
				grab(a, goal);
				tell(c, i, GRABBED, goal);
			}
		} else if (a.state == REACH) {
			a.open = toward(a.open, 1.0, p_delta * 3.0);
		} else {
			if (a.state == BACK && (moving || folding)) {
				a.head = toward(a.head, rest, static_cast<real_t>(reach));
				if (a.head.distance_to(rest) < 0.01f) {
					a.state = IDLE;
					if (!a.carry.is_empty()) {
						tell(c, i, BROUGHT, a.head);
					}
					a.carry = String();
				}
			}
			a.open = toward(a.open, 0.0, p_delta * 6.0);
		}
		pose(c, a);
	}
}

// The nearest chunk the collector's filters take in its catch circle that no arm has yet.
void CollectorArmsNative::pick(Collector &c, int p_arm, const Vector3 &p_rest) {
	if (rocks_stale_) {
		read_rocks();
	}
	if (rocks_.empty()) {
		return;
	}
	const Vector2 centre = flat(c.base.xform(Vector3(0.0f, 0.0f, -CATCH_OFFSET)));
	const Vector2 from = flat(p_rest);
	const real_t dt = static_cast<real_t>(since_chunks());
	int best = -1;
	real_t best_d = std::numeric_limits<real_t>::infinity();
	for (size_t i = 0; i < rocks_.size(); i++) {
		const Rock &r = rocks_[i];
		if (r.taken) {
			continue;
		}
		const Vector2 p = r.at + r.vel * dt;
		if (p.distance_to(centre) > static_cast<real_t>(CATCH_RADIUS)) {
			continue;
		}
		if (!c.filters.empty() && std::find(c.filters.begin(), c.filters.end(), r.name) == c.filters.end()) {
			continue;
		}
		const real_t d = from.distance_to(p);
		if (d < best_d) {
			best_d = d;
			best = static_cast<int>(i);
		}
	}
	if (best < 0) {
		return;
	}
	Arm &a = c.list[p_arm];
	rocks_[best].taken = true;
	set_dict(a.target, chunks_[best]);
	a.target["claimed"] = true;
	a.has_target = true;
	a.has_fixed = false;
	a.state = REACH;
	tell(c, p_arm, SET_OUT, p_rest);
}

Vector3 CollectorArmsNative::goal_of(const Arm &a) const {
	if (a.has_fixed) {
		return up_there(a.fixed_at);
	}
	return up_there(static_cast<Vector2>(a.target["position"]) +
			static_cast<Vector2>(a.target["velocity"]) * static_cast<real_t>(since_chunks()));
}

void CollectorArmsNative::grab(Arm &a, const Vector3 &p_at) {
	double phase = a.fixed_phase;
	if (a.has_target) {
		phase = static_cast<double>(a.target.get("phase", 0.0));
	}
	if (a.has_fixed) {
		a.carry = a.fixed_name;
		a.carry_vel = Vector2();
	} else {
		a.carry = a.target["name"];
		a.carry_vel = a.target["velocity"];
		a.target["held"] = true;
	}
	a.carry_from = flat(p_at);
	a.carry_at = time_;
	// Continue the last drift pose from rkt_pack_asteroid_chunks at pickup.
	a.carry_phase = phase + static_cast<double>(now_msec_) * 0.0008;
	a.has_target = false;
	set_dict(a.target, Dictionary());
	a.has_fixed = false;
	a.state = BACK;
}

void CollectorArmsNative::unhold(Arm &a) {
	if (a.has_target) {
		a.target.erase("claimed");
		rocks_stale_ = true;
	}
	a.has_target = false;
	set_dict(a.target, Dictionary());
}

// --- placing -------------------------------------------------------------------------------------

// The arm's curve in model space, and its head's heading in the world, if it moved.
void CollectorArmsNative::pose(const Collector &c, Arm &a) {
	if (cache_on_ && a.moved != 0 && a.key_head == a.head && a.key_open == a.open && a.key_base == c.base) {
		return;
	}
	a.key_head = a.head;
	a.key_open = a.open;
	a.key_base = c.base;
	a.moved = ++moves_;
	a.p_head = c.base.affine_inverse().xform(a.head);
	const Vector3 span = a.p_head - HEAD_REST;
	a.p_len = static_cast<double>(span.length());
	a.p_tangent = AHEAD;
	a.p_c2 = a.p_head;
	if (a.p_len > 0.05) {
		a.p_c2 = a.p_head - span.normalized() * static_cast<real_t>(a.p_len * 0.25);
		a.p_tangent = (a.p_head - a.p_c2).normalized();
		if (a.p_tangent.length() < 0.5f) {
			a.p_tangent = span.normalized();
		}
	}
	a.p_c1 = HEAD_REST + AHEAD * static_cast<real_t>(a.p_len * 0.35);
	Vector3 before = HEAD_REST;
	for (int i = 1; i <= ARC_STEPS; i++) {
		const Vector3 at = bezier(HEAD_REST, a.p_c1, a.p_c2, a.p_head, static_cast<real_t>(i) / ARC_STEPS);
		a.p_way[i] = a.p_way[i - 1] + at.distance_to(before);
		before = at;
	}
	a.tangent = c.base.basis.xform(a.p_tangent).normalized();
}

Transform3D CollectorArmsNative::part_xform(const Arm &a, int p_slot, const Transform3D &p_pivot, const Transform3D &p_pivot_inv) {
	if (p_slot == SLOT_HEAD) {
		return a.p_len < 0.01 ? Transform3D() : Transform3D(facing(a.p_tangent), a.p_head) * p_pivot_inv;
	}
	if (p_slot == SLOT_CLAW_L || p_slot == SLOT_CLAW_R) {
		if (a.p_len < 0.01 && a.key_open == 0.0) {
			return Transform3D();
		}
		const double side = p_slot == SLOT_CLAW_L ? 1.0 : -1.0;
		const Transform3D turn(Basis(Vector3(0.0f, 1.0f, 0.0f), static_cast<real_t>(side * a.key_open * CLAW_OPEN)), p_pivot.origin - HEAD_REST);
		return Transform3D(facing(a.p_tangent), a.p_head) * turn * p_pivot_inv;
	}
	const int link = p_slot - SLOT_LINK;
	if (link < 0 || link >= LINKS || a.p_len < 0.3) {
		return Transform3D();
	}
	const double way = static_cast<double>(a.p_way[ARC_STEPS]);
	const double pitch = way > LINKS * LINK_PITCH ? way / LINKS : LINK_PITCH;
	if (link >= std::min(LINKS, static_cast<int>(std::ceil(way / pitch)))) {
		return Transform3D();
	}
	// Link 0 sits just behind the head, the others along the curve back to the intake, evenly by its length: evenly
	// by its parameter, an arm reaching far to the side had gaps between its links.
	const real_t to = static_cast<real_t>(std::max(way - (link + 0.5) * pitch, 0.0));
	int piece = 1;
	while (piece < ARC_STEPS && a.p_way[piece] < to) {
		piece++;
	}
	const real_t long_ = a.p_way[piece] - a.p_way[piece - 1];
	const real_t t = (piece - 1 + (long_ > 0.0f ? (to - a.p_way[piece - 1]) / long_ : 0.0f)) / ARC_STEPS;
	const Vector3 at = bezier(HEAD_REST, a.p_c1, a.p_c2, a.p_head, t);
	const Vector3 dir = bezier_tangent(HEAD_REST, a.p_c1, a.p_c2, a.p_head, t);
	const real_t stretch = static_cast<real_t>(std::min(std::max(pitch / LINK_PITCH, 1.0), LINK_STRETCH));
	return Transform3D(facing(dir) * Basis::from_scale(Vector3(1.0f, 1.0f, stretch)), at) * p_pivot_inv;
}

int CollectorArmsNative::add_extra(const Ref<MultiMesh> &p_mm, int p_slot, const Transform3D &p_pivot) {
	Extra e;
	e.mm = p_mm;
	e.slot = p_slot;
	e.pivot = p_pivot;
	e.pivot_inv = p_pivot.affine_inverse();
	extras_.push_back(e);
	return static_cast<int>(extras_.size()) - 1;
}

// The first arms' parts of one group, where they changed; and which further arms to draw from the next frame on.
void CollectorArmsNative::place(CollectorPartsNative &g) {
	const size_t n = g.units_.size();
	Extra *extra = g.extra_ >= 0 && g.extra_ < static_cast<int>(extras_.size()) ? &extras_[g.extra_] : nullptr;
	bool changed = false;
	float *dst = nullptr;
	for (size_t i = 0; i < n; i++) {
		const Collector &c = collectors_[g.at_[i]];
		const Arm &a = c.list[0];
		if (extra != nullptr) {
			for (int j = 1; j < std::min(c.arms, static_cast<int>(c.list.size())); j++) {
				extra->next.push_back({ g.at_[i], j, g.customs_[i] });
			}
		}
		if (cache_on_ && g.seen_[i] == a.moved) {
			continue;
		}
		g.seen_[i] = a.moved;
		const Transform3D xf = g.bases_[i] * part_xform(a, g.slot_, g.pivot_, g.pivot_inv_);
		if (g.shown_[i] == xf) {
			continue;
		}
		g.shown_[i] = xf;
		g.drawn_[static_cast<int64_t>(i)] = xf;
		if (g.whole_) {
			if (dst == nullptr) {
				dst = g.buf_.ptrw();
			}
			write_xform(dst + i * STRIDE, xf);
			changed = true;
		} else if (g.mm_.is_valid()) {
			g.mm_->set_instance_transform(static_cast<int>(i), xf);
		}
	}
	if (changed) {
		g.mm_->set_buffer(g.buf_);
	}
}

// Draws the further arms told in the last frame.
void CollectorArmsNative::flush_extras() {
	for (Extra &e : extras_) {
		const int n = static_cast<int>(e.next.size());
		if (!e.mm.is_valid() || (n == 0 && e.shown.empty())) {
			continue;
		}
		bool changed = !cache_on_;
		if (e.mm->get_instance_count() < n) {
			e.mm->set_instance_count(n); // (a resize drops the instances' data: all written again)
			e.buf.resize(static_cast<int64_t>(n) * STRIDE);
			e.buf.fill(0.0f);
			e.shown.clear();
			changed = true;
		}
		const size_t had = e.shown.size();
		e.seen.resize(static_cast<size_t>(n), 0);
		e.xforms.resize(static_cast<size_t>(n));
		float *dst = nullptr;
		for (size_t i = 0; i < static_cast<size_t>(n); i++) {
			const ExtraItem &x = e.next[i];
			const Collector &c = collectors_[x.collector];
			const Arm &a = c.list[x.arm];
			const bool same = i < had && !(e.shown[i] != x);
			if (cache_on_ && same && e.seen[i] == a.moved) {
				continue;
			}
			e.seen[i] = a.moved;
			const Transform3D xf = c.base * part_xform(a, e.slot, e.pivot, e.pivot_inv);
			if (cache_on_ && same && e.xforms[i] == xf) {
				continue;
			}
			e.xforms[i] = xf;
			if (dst == nullptr) {
				dst = e.buf.ptrw();
			}
			write_xform(dst + i * STRIDE, xf);
			write_custom(dst + i * STRIDE, x.custom);
			changed = true;
		}
		if (changed && n > 0) {
			e.mm->set_buffer(e.buf);
		}
		if (e.mm->get_visible_instance_count() != n) {
			e.mm->set_visible_instance_count(n);
		}
		e.shown.swap(e.next);
		e.next.clear();
	}
}

// Moves the collectors of these groups on by `p_delta` (once a frame each) and places their arms. Returns what happened:
// [PackedInt64Array of unit, arm, Event; PackedVector3Array of where], empty when nothing did.
Array CollectorArmsNative::step_groups(const Array &p_groups, double p_delta, int64_t p_frame, const Dictionary &p_working) {
	events_ = PackedInt64Array();
	events_at_ = PackedVector3Array();
	stepped_.clear();
	if (p_frame != extra_frame_) {
		flush_extras();
		extra_frame_ = p_frame;
	}
	for (int64_t k = 0; k < p_groups.size(); k++) {
		CollectorPartsNative *g = Object::cast_to<CollectorPartsNative>(p_groups[k]);
		if (g == nullptr) {
			continue;
		}
		const size_t n = g->units_.size();
		if (g->rev_ != rev_ || g->owner_ != this) {
			for (size_t i = 0; i < n; i++) {
				collector(g->units_[i], &g->at_[i]);
			}
			if (g->owner_ != this) {
				g->seen_.assign(n, 0);
				g->owner_ = this;
			}
			g->rev_ = rev_;
		}
		for (size_t i = 0; i < n; i++) {
			Collector &c = collectors_[g->at_[i]];
			if (c.frame != p_frame) {
				c.frame = p_frame;
				c.base = g->bases_[i];
				step(c, p_delta, p_working);
				stepped_.push_back(g->at_[i]);
			}
		}
		place(*g);
	}
	return events_.is_empty() ? Array() : Array::make(events_, events_at_);
}

// Moves one collector's arms on without drawing it (tests).
Array CollectorArmsNative::advance(int64_t p_unit, const Transform3D &p_base, double p_delta, int64_t p_frame, const Dictionary &p_working) {
	events_ = PackedInt64Array();
	events_at_ = PackedVector3Array();
	int at = 0;
	Collector &c = collector(p_unit, &at);
	c.base = p_base;
	c.frame = p_frame;
	step(c, p_delta, p_working);
	stepped_.assign(1, at);
	return events_.is_empty() ? Array() : Array::make(events_, events_at_);
}

void CollectorArmsNative::set_held(int64_t p_unit, int p_arm, MeshInstance3D *p_node) {
	auto it = by_unit_.find(p_unit);
	if (it != by_unit_.end() && p_arm >= 0 && p_arm < static_cast<int>(collectors_[it->second].list.size())) {
		collectors_[it->second].list[p_arm].held = p_node != nullptr ? static_cast<uint64_t>(p_node->get_instance_id()) : 0;
	}
}

// The chunks held by the arms that just moved: `p_meshes` is name -> Mesh.
void CollectorArmsNative::place_held(const Dictionary &p_meshes, const Vector3 &p_axis, double p_scale) {
	for (int at : stepped_) {
		Collector &c = collectors_[at];
		for (int i = 0; i < std::min(c.arms, static_cast<int>(c.list.size())); i++) {
			Arm &a = c.list[i];
			const bool show = !a.carry.is_empty();
			if (!show && !a.held_shown) {
				continue;
			}
			MeshInstance3D *node = Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(a.held));
			if (node == nullptr) {
				continue;
			}
			if (show != a.held_shown) {
				a.held_shown = show;
				node->set_visible(show);
			}
			if (show) {
				node->set_mesh(p_meshes.get(a.carry, Variant()));
				const Basis spin(p_axis.normalized(), static_cast<real_t>(a.carry_phase + (time_ - a.carry_at) * 0.8));
				const real_t s = static_cast<real_t>(p_scale);
				node->set_global_transform(Transform3D(spin.scaled(Vector3(s, s, s)), a.head + a.held_tangent * HELD_OFFSET));
			}
		}
	}
	stepped_.clear();
}

// Every frame: further arms of collectors anim.gd stopped handing over (out of range) aren't drawn stale.
void CollectorArmsNative::idle(int64_t p_frame) {
	if (p_frame - extra_frame_ > 2) {
		flush_extras();
	}
}

// --- for tests and looking at --------------------------------------------------------------------

const CollectorArmsNative::Arm *CollectorArmsNative::arm_of(int64_t p_unit, int p_arm) const {
	auto it = by_unit_.find(p_unit);
	if (it == by_unit_.end() || p_arm < 0 || p_arm >= static_cast<int>(collectors_[it->second].list.size())) {
		return nullptr;
	}
	return &collectors_[it->second].list[p_arm];
}

int CollectorArmsNative::arm_count(int64_t p_unit) const {
	auto it = by_unit_.find(p_unit);
	return it == by_unit_.end() ? 0 : static_cast<int>(collectors_[it->second].list.size());
}

int CollectorArmsNative::arm_state(int64_t p_unit, int p_arm) const {
	const Arm *a = arm_of(p_unit, p_arm);
	return a == nullptr ? -1 : a->state;
}

String CollectorArmsNative::arm_carry(int64_t p_unit, int p_arm) const {
	const Arm *a = arm_of(p_unit, p_arm);
	return a == nullptr ? String() : a->carry;
}

Vector3 CollectorArmsNative::arm_head(int64_t p_unit, int p_arm) const {
	const Arm *a = arm_of(p_unit, p_arm);
	const real_t inf = std::numeric_limits<real_t>::infinity();
	return a == nullptr ? Vector3(inf, inf, inf) : a->head;
}

// Where arm `p_arm` has the part of `p_slot`, in the model's space.
Transform3D CollectorArmsNative::arm_part(int64_t p_unit, int p_arm, int p_slot, const Transform3D &p_pivot) const {
	const Arm *a = arm_of(p_unit, p_arm);
	return a == nullptr || a->moved == 0 ? Transform3D() : part_xform(*a, p_slot, p_pivot, p_pivot.affine_inverse());
}

void CollectorArmsNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_cache", "on"), &CollectorArmsNative::set_cache);
	ClassDB::bind_method(D_METHOD("set_chunk_height", "height"), &CollectorArmsNative::set_chunk_height);
	ClassDB::bind_method(D_METHOD("add_extra", "mm", "slot", "pivot"), &CollectorArmsNative::add_extra);
	ClassDB::bind_method(D_METHOD("set_collector", "unit", "arms", "speed", "moving", "folded", "filters"), &CollectorArmsNative::set_collector);
	ClassDB::bind_method(D_METHOD("forget_others", "units"), &CollectorArmsNative::forget_others);
	ClassDB::bind_method(D_METHOD("caught", "unit", "name", "at"), &CollectorArmsNative::caught);
	ClassDB::bind_method(D_METHOD("set_chunks", "list", "msec"), &CollectorArmsNative::set_chunks);
	ClassDB::bind_method(D_METHOD("chunks_changed", "list", "msec"), &CollectorArmsNative::chunks_changed);
	ClassDB::bind_method(D_METHOD("set_clock", "time", "msec"), &CollectorArmsNative::set_clock);
	ClassDB::bind_method(D_METHOD("step_groups", "groups", "delta", "frame", "working"), &CollectorArmsNative::step_groups);
	ClassDB::bind_method(D_METHOD("advance", "unit", "base", "delta", "frame", "working"), &CollectorArmsNative::advance);
	ClassDB::bind_method(D_METHOD("set_held", "unit", "arm", "node"), &CollectorArmsNative::set_held);
	ClassDB::bind_method(D_METHOD("place_held", "meshes", "axis", "scale"), &CollectorArmsNative::place_held);
	ClassDB::bind_method(D_METHOD("idle", "frame"), &CollectorArmsNative::idle);
	ClassDB::bind_method(D_METHOD("reset"), &CollectorArmsNative::reset);
	ClassDB::bind_method(D_METHOD("arm_count", "unit"), &CollectorArmsNative::arm_count);
	ClassDB::bind_method(D_METHOD("arm_state", "unit", "arm"), &CollectorArmsNative::arm_state);
	ClassDB::bind_method(D_METHOD("arm_carry", "unit", "arm"), &CollectorArmsNative::arm_carry);
	ClassDB::bind_method(D_METHOD("arm_head", "unit", "arm"), &CollectorArmsNative::arm_head);
	ClassDB::bind_method(D_METHOD("arm_part", "unit", "arm", "slot", "pivot"), &CollectorArmsNative::arm_part);
	BIND_ENUM_CONSTANT(IDLE);
	BIND_ENUM_CONSTANT(REACH);
	BIND_ENUM_CONSTANT(BACK);
	BIND_ENUM_CONSTANT(NEW_ARM);
	BIND_ENUM_CONSTANT(SET_OUT);
	BIND_ENUM_CONSTANT(GRABBED);
	BIND_ENUM_CONSTANT(BROUGHT);
}
