// SPDX-License-Identifier: GPL-3.0-or-later
// AnimNative: see anim_native.h.

#include "anim_native.h"

#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/core/object.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <unordered_map>
#include <vector>

using namespace godot;

namespace {

inline double gd_fposmod(double x, double y) {
	double r = std::fmod(x, y);
	if (r < 0.0) {
		r += y;
	}
	if (r >= y) {
		r = 0.0;
	}
	return r;
}

inline double gd_wrapf(double value, double min_v, double max_v) {
	double range = max_v - min_v;
	if (range == 0.0) {
		return min_v;
	}
	double res = value - (range * std::floor((value - min_v) / range));
	if (res >= max_v) {
		res = min_v;
	}
	return res;
}

inline double gd_move_toward(double from, double to, double delta) {
	double d = to - from;
	if (std::abs(d) <= delta) {
		return to;
	}
	return from + (d > 0.0 ? delta : -delta);
}

inline double gd_clamp(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline int64_t variant_to_int64(const Variant &v, int64_t def = 0) {
	Variant::Type t = v.get_type();
	if (t == Variant::INT) {
		return static_cast<int64_t>(v);
	}
	if (t == Variant::FLOAT) {
		return static_cast<int64_t>(static_cast<double>(v));
	}
	return def;
}

inline double variant_to_double(const Variant &v, double def = 0.0) {
	Variant::Type t = v.get_type();
	if (t == Variant::FLOAT) {
		return static_cast<double>(v);
	}
	if (t == Variant::INT) {
		return static_cast<double>(static_cast<int64_t>(v));
	}
	return def;
}

inline void write_buf_xform(float *dst, const Transform3D &t) {
	const Basis &b = t.basis;
	const Vector3 &o = t.origin;
	dst[0] = b.rows[0].x;
	dst[1] = b.rows[0].y;
	dst[2] = b.rows[0].z;
	dst[3] = o.x;
	dst[4] = b.rows[1].x;
	dst[5] = b.rows[1].y;
	dst[6] = b.rows[1].z;
	dst[7] = o.y;
	dst[8] = b.rows[2].x;
	dst[9] = b.rows[2].y;
	dst[10] = b.rows[2].z;
	dst[11] = o.z;
}

inline void write_buf_custom(float *dst, const Color &c) {
	dst[0] = c.r;
	dst[1] = c.g;
	dst[2] = c.b;
	dst[3] = c.a;
}

inline std::string to_std_string(const String &s) {
	CharString cs = s.utf8();
	return std::string(cs.get_data(), static_cast<size_t>(cs.length()));
}

const double TANK_CIRCLES[3][3] = {
	{ -1.06, 0.34, 0.28 },
	{ 0.82, 0.22, 0.16 },
	{ 1.24, 0.39, 0.23 },
};
constexpr double TANK_CLEAT_START_Y = 0.85;
constexpr double TANK_CLEAT_TOP_Z = 0.62;

constexpr double SPIDER_STEP_LIFT = 0.7;
constexpr double SPIDER_STEP_SPEED = 9.0;
constexpr double SPIDER_STEP_MIN_TIME = 0.12;
constexpr double SPIDER_STEP_TIDY = 0.25;
constexpr double SPIDER_STEP_LEAD = 0.35;

inline Basis spider_frame(const Vector3 &d) {
	Vector3 z = d.normalized();
	Vector3 x = Vector3(0.0f, 1.0f, 0.0f).cross(z);
	if (x.length() < static_cast<real_t>(0.001)) {
		x = Vector3(1.0f, 0.0f, 0.0f);
	}
	x = x.normalized();
	return Basis(x, z.cross(x), z);
}

inline Transform3D spider_segment_xf(const Vector3 &a0, const Vector3 &b0, const Vector3 &a1, const Vector3 &b1) {
	Basis f0 = spider_frame(b0 - a0);
	Basis f1 = spider_frame(b1 - a1);
	real_t len0 = std::max((b0 - a0).length(), static_cast<real_t>(0.001));
	real_t stretch = (b1 - a1).length() / len0;
	Basis basis = f1 * Basis::from_scale(Vector3(1.0f, 1.0f, stretch)) * f0.transposed();
	return Transform3D(basis, a1 - basis.xform(a0));
}

} // namespace

// =================================================================================================
// anim.gd state store & multi-mesh buffer packing
// =================================================================================================

int32_t AnimNative::find_anim_slot(const Variant &p_key) const {
	if (p_key.get_type() == Variant::INT) {
		int64_t ik = static_cast<int64_t>(p_key);
		auto it = anim_int_map_.find(ik);
		return it != anim_int_map_.end() ? it->second : -1;
	}
	String sk = p_key.stringify();
	auto it = anim_str_map_.find(sk);
	return it != anim_str_map_.end() ? it->value : -1;
}

int32_t AnimNative::get_or_create_anim_slot(const Variant &p_key) {
	int32_t existing = find_anim_slot(p_key);
	if (existing >= 0) {
		return existing;
	}
	int32_t slot = -1;
	if (!free_anim_slots_.empty()) {
		slot = free_anim_slots_.back();
		free_anim_slots_.pop_back();
		anim_states_[static_cast<size_t>(slot)] = AnimEntityState();
	} else {
		slot = static_cast<int32_t>(anim_states_.size());
		anim_states_.emplace_back();
	}
	AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
	st.used = true;
	st.key = p_key;
	st.key_hash = p_key.hash();
	st.sweep_pos = static_cast<int32_t>(active_anim_slots_.size());
	active_anim_slots_.push_back(slot);
	if (p_key.get_type() == Variant::INT) {
		anim_int_map_[static_cast<int64_t>(p_key)] = slot;
	} else {
		anim_str_map_[p_key.stringify()] = slot;
	}
	return slot;
}

void AnimNative::erase_anim_slot(int32_t slot) {
	if (slot < 0 || slot >= static_cast<int32_t>(anim_states_.size())) {
		return;
	}
	AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
	if (!st.used) {
		return;
	}
	if (st.key.get_type() == Variant::INT) {
		anim_int_map_.erase(static_cast<int64_t>(st.key));
	} else {
		anim_str_map_.erase(st.key.stringify());
	}
	int32_t pos = st.sweep_pos;
	if (pos >= 0 && pos < static_cast<int32_t>(active_anim_slots_.size())) {
		int32_t last_slot = active_anim_slots_.back();
		active_anim_slots_[static_cast<size_t>(pos)] = last_slot;
		active_anim_slots_.pop_back();
		if (last_slot != slot) {
			anim_states_[static_cast<size_t>(last_slot)].sweep_pos = pos;
		}
		if (native_sweep_idx_ > pos && native_sweep_idx_ == static_cast<int32_t>(active_anim_slots_.size()) + 1) {
			native_sweep_idx_--;
		}
	}
	st = AnimEntityState();
	free_anim_slots_.push_back(slot);
}

void AnimNative::anim_reset() {
	anim_states_.clear();
	free_anim_slots_.clear();
	active_anim_slots_.clear();
	anim_int_map_.clear();
	anim_str_map_.clear();
	wounds_.clear();
	speeds_.clear();
	native_sweep_idx_ = 0;
	tick_chunks_.clear();
}

static inline uint64_t pack_anim_chunk_key(int32_t cx, int32_t cy) {
	return (uint64_t(uint32_t(cx)) << 32) | uint64_t(uint32_t(cy));
}

static inline bool is_anim_ticked_kind(int32_t kind) {
	return !(kind < AnimNative::KIND_WORM || kind == AnimNative::KIND_STILL || kind == AnimNative::KIND_TIMED
			|| kind == AnimNative::KIND_LIT || kind == AnimNative::KIND_SWITCH);
}

void AnimNative::ensure_tick_sns() {
	if (!tick_sn_ready_) {
		sn_look_ = StringName("look");
		sn_kind_ = StringName("kind");
		sn_silo_door_ = StringName("silo_door");
		sn_anim_tick_groups_ = StringName("anim_tick_groups");
		sn_anim_groups_ = StringName("anim_groups");
		tick_sn_ready_ = true;
	}
}

void AnimNative::anim_tick_clear_chunks() {
	tick_chunks_.clear();
}

void AnimNative::anim_tick_erase_chunk(int32_t p_cx, int32_t p_cy) {
	tick_chunks_.erase(pack_anim_chunk_key(p_cx, p_cy));
}

PackedInt32Array AnimNative::anim_tick_set_chunk(int32_t p_cx, int32_t p_cy, const Array &p_groups) {
	ensure_tick_sns();
	const uint64_t key = pack_anim_chunk_key(p_cx, p_cy);
	PackedInt32Array assigned_slots;
	const int64_t n = p_groups.size();
	if (n == 0) {
		tick_chunks_.erase(key);
		return assigned_slots;
	}
	const auto old_it = tick_chunks_.find(key);
	const bool has_old = (old_it != tick_chunks_.end() && !old_it->second.groups.empty());
	std::unordered_map<uint64_t, size_t> old_index;
	if (has_old && old_it->second.groups.size() > 32) {
		const auto &og = old_it->second.groups;
		old_index.reserve(og.size());
		for (size_t oi = 0; oi < og.size(); oi++) {
			old_index[og[oi].obj_id] = oi;
		}
	}
	assigned_slots.resize(n);
	int32_t *sw = assigned_slots.ptrw();
	TickChunkReg reg;
	reg.cx = p_cx;
	reg.cy = p_cy;
	reg.groups.reserve(static_cast<size_t>(n));
	for (int64_t i = 0; i < n; i++) {
		sw[i] = -1;
		Object *go = p_groups[i];
		if (go == nullptr) {
			continue;
		}
		const int32_t kind = static_cast<int32_t>(variant_to_int64(go->get(sn_kind_), 0));
		if (!is_anim_ticked_kind(kind)) {
			continue;
		}
		TickGroupSlot slot;
		slot.obj_id = static_cast<uint64_t>(go->get_instance_id());
		slot.kind = kind;
		slot.silo_door = static_cast<bool>(go->get(sn_silo_door_));
		slot.look_gated = (kind == KIND_HATCH || kind == KIND_ROBOPORT);
		const double gd_look = static_cast<double>(go->get(sn_look_));
		slot.look_timer = gd_look;
		slot.last_gd_look = gd_look;
		if (slot.look_gated && has_old) {
			const auto &og = old_it->second.groups;
			const TickGroupSlot *prev = nullptr;
			if (!old_index.empty()) {
				const auto fi = old_index.find(slot.obj_id);
				if (fi != old_index.end()) {
					prev = &og[fi->second];
				}
			} else {
				for (const TickGroupSlot &cand : og) {
					if (cand.obj_id == slot.obj_id) {
						prev = &cand;
						break;
					}
				}
			}
			if (prev != nullptr && prev->look_gated && prev->kind == kind) {
				const bool gd_changed = (gd_look != prev->last_gd_look) ||
						(std::isnan(gd_look) != std::isnan(prev->last_gd_look));
				if (!gd_changed) {
					slot.look_timer = prev->look_timer;
					slot.last_gd_look = prev->last_gd_look;
				}
			}
		}
		const int32_t slot_idx = static_cast<int32_t>(reg.groups.size());
		reg.groups.push_back(slot);
		if (slot.look_gated) {
			sw[i] = slot_idx;
		}
	}
	if (reg.groups.empty()) {
		tick_chunks_.erase(key);
		assigned_slots.resize(0);
		return assigned_slots;
	}
	tick_chunks_[key] = std::move(reg);
	return assigned_slots;
}

void AnimNative::anim_tick_set_group_look(int32_t p_cx, int32_t p_cy, int32_t p_slot, double p_look) {
	auto it = tick_chunks_.find(pack_anim_chunk_key(p_cx, p_cy));
	if (it == tick_chunks_.end()) {
		return;
	}
	if (p_slot >= 0 && static_cast<size_t>(p_slot) < it->second.groups.size()) {
		TickGroupSlot &slot = it->second.groups[static_cast<size_t>(p_slot)];
		slot.look_timer = p_look;
		slot.last_gd_look = p_look;
	}
}

Array AnimNative::anim_tick_select_registered(const Vector2 &p_focus, double p_radius, double p_turret_radius,
		double p_delta, bool p_check_behind, const Dictionary &p_bc_hidden,
		const Dictionary &p_bc_to_hide, const Dictionary &p_bc_to_show) {
	Array out_groups;
	PackedInt32Array out_kinds;
	PackedInt32Array out_slots;

	if (!tick_chunks_.empty()) {
		const int32_t lo_x = static_cast<int32_t>(std::floor((double(p_focus.x) - p_turret_radius) / 32.0));
		const int32_t lo_y = static_cast<int32_t>(std::floor((double(p_focus.y) - p_turret_radius) / 32.0));
		const int32_t hi_x = static_cast<int32_t>(std::floor((double(p_focus.x) + p_turret_radius) / 32.0));
		const int32_t hi_y = static_cast<int32_t>(std::floor((double(p_focus.y) + p_turret_radius) / 32.0));
		const int64_t grid_cells = static_cast<int64_t>(hi_x - lo_x + 1) * static_cast<int64_t>(hi_y - lo_y + 1);
		std::vector<TickChunkReg *> matched;
		if (static_cast<int64_t>(tick_chunks_.size()) <= grid_cells) {
			matched.reserve(tick_chunks_.size());
			for (auto &kv : tick_chunks_) {
				TickChunkReg &r = kv.second;
				if (r.cx >= lo_x && r.cx <= hi_x && r.cy >= lo_y && r.cy <= hi_y) {
					matched.push_back(&r);
				}
			}
			if (matched.size() > 1) {
				std::sort(matched.begin(), matched.end(), [](const TickChunkReg *a, const TickChunkReg *b) {
					if (a->cy != b->cy) {
						return a->cy < b->cy;
					}
					return a->cx < b->cx;
				});
			}
		} else {
			matched.reserve(static_cast<size_t>(std::min<int64_t>(grid_cells, 128)));
			for (int32_t cy = lo_y; cy <= hi_y; cy++) {
				for (int32_t cx = lo_x; cx <= hi_x; cx++) {
					auto it = tick_chunks_.find(pack_anim_chunk_key(cx, cy));
					if (it != tick_chunks_.end()) {
						matched.push_back(&it->second);
					}
				}
			}
		}

		for (TickChunkReg *reg : matched) {
			if (p_check_behind) {
				const Vector2i c(reg->cx, reg->cy);
				if (p_bc_hidden.has(c) || p_bc_to_hide.has(c) || p_bc_to_show.has(c)) {
					continue;
				}
			}
			const Vector2 rpos(static_cast<real_t>(reg->cx * 32), static_cast<real_t>(reg->cy * 32));
			const Vector2 rend(rpos.x + 32.0f, rpos.y + 32.0f);
			const double dist = static_cast<double>(p_focus.clamp(rpos, rend).distance_to(p_focus));
			if (dist > p_turret_radius) {
				continue;
			}
			const bool near = (dist <= p_radius);
			const size_t ng = reg->groups.size();
			for (size_t gi = 0; gi < ng; gi++) {
				TickGroupSlot &g = reg->groups[gi];
				if (!near && g.kind != KIND_TURRET && !g.silo_door) {
					continue;
				}
				if (g.look_gated) {
					const double next_look = g.look_timer - p_delta;
					if (next_look > 0.0) {
						g.look_timer = next_look;
						continue;
					}
					g.look_timer = next_look;
				}
				Object *go = ObjectDB::get_instance(ObjectID(g.obj_id));
				if (go == nullptr) {
					continue;
				}
				out_groups.append(Variant(go));
				out_kinds.push_back(g.kind);
				out_slots.push_back(g.look_gated ? static_cast<int32_t>(gi) : -1);
			}
		}
	}

	Array res;
	res.resize(3);
	res[0] = out_groups;
	res[1] = out_kinds;
	res[2] = out_slots;
	return res;
}

Array AnimNative::anim_tick_scan_grid(const Dictionary &p_world_chunks, const Vector2 &p_focus, double p_radius,
		double p_turret_radius, bool p_use_tick_groups, bool p_check_behind,
		const Dictionary &p_bc_hidden, const Dictionary &p_bc_to_hide, const Dictionary &p_bc_to_show) {
	ensure_tick_sns();
	Array out_groups;
	PackedInt32Array out_kinds;

	if (!p_world_chunks.is_empty()) {
		const int32_t lo_x = static_cast<int32_t>(std::floor((double(p_focus.x) - p_turret_radius) / 32.0));
		const int32_t lo_y = static_cast<int32_t>(std::floor((double(p_focus.y) - p_turret_radius) / 32.0));
		const int32_t hi_x = static_cast<int32_t>(std::floor((double(p_focus.x) + p_turret_radius) / 32.0));
		const int32_t hi_y = static_cast<int32_t>(std::floor((double(p_focus.y) + p_turret_radius) / 32.0));
		const StringName &prop = p_use_tick_groups ? sn_anim_tick_groups_ : sn_anim_groups_;
		for (int32_t cy = lo_y; cy <= hi_y; cy++) {
			for (int32_t cx = lo_x; cx <= hi_x; cx++) {
				const Vector2i c(cx, cy);
				if (p_check_behind && (p_bc_hidden.has(c) || p_bc_to_hide.has(c) || p_bc_to_show.has(c))) {
					continue;
				}
				if (!p_world_chunks.has(c)) {
					continue;
				}
				Object *cv = p_world_chunks[c];
				if (cv == nullptr) {
					continue;
				}
				const Variant tv = cv->get(prop);
				if (tv.get_type() != Variant::ARRAY) {
					continue;
				}
				const Array ticked = tv;
				const int64_t nt = ticked.size();
				if (nt == 0) {
					continue;
				}
				const Vector2 rpos(static_cast<real_t>(cx * 32), static_cast<real_t>(cy * 32));
				const Vector2 rend(rpos.x + 32.0f, rpos.y + 32.0f);
				const double dist = static_cast<double>(p_focus.clamp(rpos, rend).distance_to(p_focus));
				if (dist > p_turret_radius) {
					continue;
				}
				const bool near = (dist <= p_radius);
				for (int64_t gi = 0; gi < nt; gi++) {
					Object *go = ticked[gi];
					if (go == nullptr) {
						continue;
					}
					const int32_t kind = static_cast<int32_t>(variant_to_int64(go->get(sn_kind_), 0));
					if (!is_anim_ticked_kind(kind)) {
						continue;
					}
					if (!near && kind != KIND_TURRET && !static_cast<bool>(go->get(sn_silo_door_))) {
						continue;
					}
					out_groups.append(Variant(go));
					out_kinds.push_back(kind);
				}
			}
		}
	}

	Array res;
	res.resize(2);
	res[0] = out_groups;
	res[1] = out_kinds;
	return res;
}

int AnimNative::anim_state_count() const {
	return static_cast<int>(active_anim_slots_.size());
}

void AnimNative::anim_ensure_key(const Variant &p_key) {
	get_or_create_anim_slot(p_key);
}

void AnimNative::anim_set_wound(int64_t p_unit, double p_packed) {
	if (p_packed == 0.0) {
		wounds_.erase(p_unit);
	} else {
		wounds_[p_unit] = p_packed;
	}
}

void AnimNative::anim_clear_wounds() {
	wounds_.clear();
}

// How fast a machine's parts move while it works, in sixteenths of its models' own speed. Taken up by the next write of its
// instances; its always-moving parts and a splitter's rollers keep their speed.
void AnimNative::anim_set_speed(int64_t p_unit, int p_sixteenths) {
	if (p_sixteenths <= 0 || p_sixteenths == SPEED_ONE) {
		speeds_.erase(p_unit);
	} else {
		speeds_[p_unit] = std::min(p_sixteenths, 255);
	}
}

// The goal, SPIN_UP and SPIN_DOWN as factorio_material.gdshaderinc's anim_loops() has them.
double AnimNative::motion_speed_at(const MotionState &m, double t) {
	double goal = m.on ? m.factor / 16.0 : 0.0;
	double tau = m.on ? SPIN_UP : SPIN_DOWN;
	return goal + (m.speed - goal) * std::exp(-(t - m.at) / tau);
}

double AnimNative::motion_dist_at(const MotionState &m, double t) {
	double goal = m.on ? m.factor / 16.0 : 0.0;
	double tau = m.on ? SPIN_UP : SPIN_DOWN;
	return m.dist + goal * (t - m.at) + (m.speed - goal) * tau * (1.0 - std::exp(-(t - m.at) / tau));
}

double AnimNative::motion_glow_goal(const MotionState &m) {
	if (!m.glowing) {
		return 0.0;
	}
	return m.step > 0 ? std::pow(static_cast<double>(m.step) / HEAT_STEPS, HEAT_GAMMA) : 1.0;
}

double AnimNative::motion_glow_at(const MotionState &m, double t) {
	double goal = motion_glow_goal(m);
	double tau = m.glowing ? GLOW_UP : GLOW_DOWN;
	return goal + (m.glow - goal) * std::exp(-(t - m.at) / tau);
}

void AnimNative::motion_change(MotionState &m, double t, bool on_now, bool glowing_now, int factor, int step_now) {
	m.dist = motion_dist_at(m, t);
	m.speed = motion_speed_at(m, t);
	m.glow = motion_glow_at(m, t);
	m.at = t;
	m.on = on_now;
	m.glowing = glowing_now;
	m.factor = factor;
	m.step = step_now;
}

bool AnimNative::motion_at_rest(const MotionState &m) {
	return m.dist == 0.0 && m.speed == 0.0 && !m.on;
}

double AnimNative::lin_amount(const LinState &l, double rate, double phase, double t) {
	return gd_move_toward(l.amount, l.open ? phase : 0.0, rate * (t - l.at));
}

double AnimNative::anim_dist_at(const Variant &p_key, double p_time) const {
	int32_t slot = find_anim_slot(p_key);
	if (slot < 0) {
		return -1.0;
	}
	return motion_dist_at(anim_states_[static_cast<size_t>(slot)].motion, p_time);
}

Array AnimNative::anim_get_linear(const Variant &p_key, const String &p_part_kind, double p_time,
		double p_rate, double p_phase, bool p_apply, bool p_open) {
	int32_t slot = get_or_create_anim_slot(p_key);
	AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
	std::string pk = to_std_string(p_part_kind);
	auto it = st.lin.find(pk);
	if (it == st.lin.end()) {
		LinState ls{ p_time, 0.0, false };
		it = st.lin.emplace(pk, ls).first;
	}
	if (p_apply && it->second.open != p_open) {
		it->second.amount = lin_amount(it->second, p_rate, p_phase, p_time);
		it->second.at = p_time;
		it->second.open = p_open;
	}
	Array out;
	out.resize(3);
	out[0] = it->second.at;
	out[1] = it->second.amount;
	out[2] = it->second.open;
	return out;
}

void AnimNative::anim_set_linear(const Variant &p_key, const String &p_part_kind, double p_at,
		double p_amount, bool p_open) {
	int32_t slot = get_or_create_anim_slot(p_key);
	AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
	st.lin[to_std_string(p_part_kind)] = LinState{ p_at, p_amount, p_open };
}

void AnimNative::anim_set_strike(const Variant &p_key, double p_time) {
	int32_t slot = get_or_create_anim_slot(p_key);
	AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
	double age = p_time - st.strike_at;
	double level = 0.0;
	if (age < STRIKE_GONE) {
		level = age < STRIKE_RISE ? age / STRIKE_RISE : std::exp(-(age - STRIKE_RISE) / STRIKE_FADE * 3.0);
	}
	st.strike_at = p_time - std::min(level, 1.0) * STRIKE_RISE;
}

Color AnimNative::write_anim_instance(int32_t slot, int kind, int64_t unit, uint8_t stateful_src,
		uint8_t hint_sg, bool has_part, const std::string &part_kind, double part_rate,
		double part_phase, bool always, bool roller, bool scatter, bool is_silo_door,
		int lit_mask, bool woundable, const Dictionary &working, const Dictionary &arm_working,
		const Dictionary &heat_working, const Dictionary &world_entities, const Dictionary &gd_wounds,
		double time, int epoch, int &writes_acc) {
	AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
	double start = static_cast<double>(epoch) * EPOCH_SEC;
	int parity = (epoch % 2 != 0) ? 2 : 0;

	const Dictionary *wptr = &working;
	if (stateful_src == STATE_ARM) {
		wptr = &arm_working;
	} else if (stateful_src == STATE_HEAT || stateful_src == STATE_POWER) { // anim.gd keeps both in it
		wptr = &heat_working;
	}
	const Dictionary &wdict = *wptr;
	Variant unit_var(unit);
	int64_t state_val = wdict.has(unit_var) ? variant_to_int64(wdict[unit_var], 0) : 0;

	Color custom;
	if (kind == KIND_GLOW || kind == KIND_TIMED) {
		// A heat pipe's glow is its temperature's; so is a heat exchanger's, while its parts follow its working state
		// (heat_working holds only units whose glow is their heat).
		bool lit = state_val == 1;
		int step = 0;
		if (stateful_src == STATE_HEAT || stateful_src == STATE_REPORTED) {
			int64_t heat_val = stateful_src == STATE_HEAT ? state_val
					: (heat_working.has(unit_var) ? variant_to_int64(heat_working[unit_var], 0) : -1);
			if (heat_val >= HEAT_GUESS_BASE) {
				step = std::min(static_cast<int>(heat_val - HEAT_GUESS_BASE), HEAT_STEPS);
				lit = lit && step > 0;
			} else if (heat_val >= HEAT_STEP_BASE) {
				step = std::min(static_cast<int>(heat_val - HEAT_STEP_BASE), HEAT_STEPS);
				lit = step > 0;
			}
		}
		MotionState *mp = &st.motion;
		if (roller) {
			if (!st.has_rollers) {
				st.has_rollers = true;
				st.rollers = MotionState();
			}
			mp = &st.rollers;
		}
		MotionState &m = *mp;
		int factor = SPEED_ONE;
		if (!always && !roller && !m.always && !speeds_.empty()) {
			auto sit = speeds_.find(unit);
			if (sit != speeds_.end()) {
				factor = sit->second;
			}
		}
		if (!m.started) {
			m.factor = factor;
			m.started = true;
			m.always = always;
			m.stateful = (stateful_src != 0);
			m.at = time;
			m.on = (always || state_val == 1) && state_val != SWITCHED_OFF;
			m.glowing = !m.stateful || lit;
			m.step = m.glowing && m.stateful ? step : 0;
			m.glow = motion_glow_goal(m);
		} else {
			m.always = m.always || always;
			bool on_now = (m.always || state_val == 1) && state_val != SWITCHED_OFF;
			bool glowing_now = !m.stateful || lit;
			int step_now = glowing_now && m.stateful ? step : 0;
			if (on_now != m.on || glowing_now != m.glowing || factor != m.factor || step_now != m.step) {
				motion_change(m, time, on_now, glowing_now, factor, step_now);
				if (m.always) {
					m.speed = on_now ? 1.0 : 0.0;
				}
			}
		}
		if (m.at < start) {
			motion_change(m, start, m.on, m.glowing, m.factor, m.step);
		}
		double loops = 0.0;
		if (has_part && !motion_at_rest(m)) {
			double sc = scatter ? static_cast<double>(st.key_hash & 0xffu) / 256.0 : 0.0;
			loops = gd_fposmod(part_rate * m.dist + part_phase + sc, 1.0);
		}
		int flags = (m.on ? 1 : 0) + parity + (m.glowing ? 4 : 0) + (state_val == SWITCHED_OFF ? 8 : 0) + HEAT_STEP_FLAG * (m.step % HEAT_STEPS);
		// From flag 16 up: the factor (none: 1.0x, its speed then as it is), with it that speed over 16.
		double speed = std::min(m.speed, 0.999);
		if (m.factor != SPEED_ONE || m.speed > 1.001) {
			flags += 16 * m.factor;
			speed = std::min(m.speed / 16.0, 0.999);
		}
		custom = Color(
				static_cast<float>(m.at - start),
				static_cast<float>(loops),
				static_cast<float>(-(1.0 + static_cast<double>(flags) + speed)),
				static_cast<float>(m.glow));
	} else if (kind == KIND_LIT) {
		bool shown = false;
		double t = 0.0;
		if (part_kind == "lit_strike") {
			shown = (time - st.strike_at) < STRIKE_GONE;
			t = shown ? (st.strike_at - start) : 0.0;
		} else {
			int64_t sig_val = state_val;
			if (sig_val == 0 && !wdict.has(unit_var)) {
				if (hint_sg > 0) {
					sig_val = static_cast<int64_t>(hint_sg);
				} else if (world_entities.has(unit_var)) {
					Variant rec_var = world_entities[unit_var];
					if (rec_var.get_type() == Variant::OBJECT) {
						Object *rec_obj = rec_var;
						if (rec_obj != nullptr) {
							Variant extra_var = rec_obj->get("extra");
							if (extra_var.get_type() == Variant::DICTIONARY) {
								Dictionary extra = extra_var;
								if (extra.has("sg")) {
									sig_val = variant_to_int64(extra["sg"], 0);
								}
							}
						}
					}
				}
			}
			shown = (sig_val >= 1 && sig_val <= 30 && ((lit_mask >> sig_val) & 1) != 0);
		}
		custom = Color(
				static_cast<float>(t),
				0.0f,
				static_cast<float>(-(1.0 + (shown ? 1.0 : 0.0) + static_cast<double>(parity))),
				1.0f);
	} else {
		if (kind == KIND_HATCH && is_silo_door && st.lin.find(part_kind) == st.lin.end()) {
			if (state_val == SILO_RISING || state_val == SILO_UP) {
				st.lin[part_kind] = LinState{ time, part_phase, true };
			}
		}
		auto it = st.lin.find(part_kind);
		if (it == st.lin.end()) {
			it = st.lin.emplace(part_kind, LinState{ time, 0.0, false }).first;
		}
		if (kind == KIND_SWITCH) {
			bool open_target = (state_val == 1);
			if (it->second.open != open_target) {
				it->second.amount = lin_amount(it->second, part_rate, part_phase, time);
				it->second.at = time;
				it->second.open = open_target;
			}
		}
		if (it->second.at < start) {
			it->second.amount = lin_amount(it->second, part_rate, part_phase, start);
			it->second.at = start;
		}
		bool glowing = (stateful_src == 0 || state_val == 1);
		custom = Color(
				static_cast<float>(it->second.at - start),
				static_cast<float>(it->second.amount),
				static_cast<float>(-(1.0 + (it->second.open ? 1.0 : 0.0) + static_cast<double>(parity) + (glowing ? 4.0 : 0.0))),
				glowing ? 1.0f : 0.0f);
	}

	if (woundable) {
		double wval = 0.0;
		auto wit = wounds_.find(unit);
		if (wit != wounds_.end()) {
			wval = wit->second;
		} else if (gd_wounds.has(unit_var)) {
			wval = variant_to_double(gd_wounds[unit_var], 0.0);
		}
		custom.b = static_cast<float>(wval);
	}
	writes_acc++;
	return custom;
}

// What an `ht` changes in the glow of the units whose temperature came. p_kinds: unit -> [minimum_glow_temperature,
// max_temperature, 1 when it goes by its work without an entry here (a heat exchanger)], or a zero Vector3 for units
// whose glow isn't their heat; p_before: what they had. A unit that isn't heard keeps what it had, so the edge of the
// bridge's radius and a lost message darken nothing. p_whole (--heat-glow=onoff): lit or dark at the minimum alone, and
// dark when no longer heard. Returns [now, changed units, units not in p_kinds yet].
Array AnimNative::anim_heat_levels(const Dictionary &p_temps, const Dictionary &p_kinds, const Dictionary &p_before, bool p_whole) const {
	Dictionary now = p_whole ? Dictionary() : p_before.duplicate();
	PackedInt64Array changed;
	PackedInt64Array unknown;
	const Array units = p_temps.keys();
	for (int64_t i = 0; i < units.size(); i++) {
		const int64_t id = variant_to_int64(units[i], 0);
		const Variant unit(id);
		if (!p_kinds.has(unit)) {
			unknown.push_back(id);
			continue;
		}
		const Vector3 kind = p_kinds[unit];
		const double lo = kind.x;
		const double hi = kind.y;
		if (hi <= lo) {
			continue;
		}
		const double t = variant_to_double(p_temps[units[i]], 0.0);
		const int64_t was = p_before.has(unit) ? variant_to_int64(p_before[unit], 0) : 0;
		if (p_whole) {
			if (t >= lo) {
				now[unit] = 1;
				if (was != 1) {
					changed.push_back(id);
				}
			}
			continue;
		}
		const double exact = std::min(std::max((t - lo) / (hi - lo), 0.0), 1.0) * HEAT_STEPS;
		int step = static_cast<int>(std::lround(exact));
		const bool heard = was >= HEAT_STEP_BASE && was < HEAT_GUESS_BASE;
		const int step_was = heard ? static_cast<int>(was - HEAT_STEP_BASE) : 0;
		if ((heard || was == 0) && std::abs(exact - step_was) <= 0.5 + HEAT_HOLD * HEAT_STEPS / (hi - lo)) {
			step = step_was;
		}
		const int64_t value = step > 0 || kind.z > 0.5 ? HEAT_STEP_BASE + step : 0; // (a dark heat pipe needs no entry)
		if (value == was) {
			continue;
		}
		if (value > 0) {
			now[unit] = value;
		} else {
			now.erase(unit);
		}
		changed.push_back(id);
	}
	if (p_whole) {
		const Array before = p_before.keys();
		for (int64_t i = 0; i < before.size(); i++) {
			if (!now.has(before[i])) {
				changed.push_back(variant_to_int64(before[i], 0));
			}
		}
	}
	Array out;
	out.push_back(now);
	out.push_back(changed);
	out.push_back(unknown);
	return out;
}

// One of Factorio's glow pictures (RGBA8) added to a canvas (RGBA8) with its corner at x, y: its colours times its
// alpha, as two layers of light lie over each other (glow_layers.gd).
PackedByteArray AnimNative::glow_lay(PackedByteArray p_canvas, int p_width, int p_height, const PackedByteArray &p_picture, int p_picture_width,
		int p_picture_height, int p_x, int p_y) const {
	if (p_canvas.size() < static_cast<int64_t>(p_width) * p_height * 4 ||
			p_picture.size() < static_cast<int64_t>(p_picture_width) * p_picture_height * 4) {
		return p_canvas;
	}
	uint8_t *to = p_canvas.ptrw();
	const uint8_t *from = p_picture.ptr();
	for (int y = std::max(0, -p_y); y < p_picture_height && y + p_y < p_height; y++) {
		for (int x = std::max(0, -p_x); x < p_picture_width && x + p_x < p_width; x++) {
			const uint8_t *src = from + (static_cast<int64_t>(y) * p_picture_width + x) * 4;
			uint8_t *dst = to + (static_cast<int64_t>(y + p_y) * p_width + x + p_x) * 4;
			for (int k = 0; k < 3; k++) {
				dst[k] = static_cast<uint8_t>(std::min(255, dst[k] + (src[k] * src[3] + 127) / 255));
			}
			dst[3] = 255;
		}
	}
	return p_canvas;
}

// Which of a chunk's machines need something done to their glow (glow_layers.gd): [their indices, every machine's state
// now]. A state: -1 out of reach or gone, else 1 while it works, plus twice the heat's share in 32nds. `p_was`: the
// states as last acted on, -2 for one never seen; a machine in reach stays so for GLOW_SLACK tiles more. `p_ranges`:
// where its heat's glow begins and is whole, nothing between them for one without; `p_guess`: the temperature taken for a
// working one that was never heard.
Array AnimNative::glow_machine_changes(const PackedInt64Array &p_units, const PackedVector2Array &p_at, const PackedVector2Array &p_ranges,
		const PackedInt32Array &p_was, const Dictionary &p_entities, const Dictionary &p_working, const Dictionary &p_temps,
		const Vector2 &p_focus, double p_radius, double p_guess) const {
	constexpr double GLOW_SLACK = 8.0; // working_glow.gd's fires have the same
	constexpr double SHARES = 32.0;
	PackedInt32Array changed;
	PackedInt32Array now;
	const int64_t n = std::min(std::min(p_units.size(), p_at.size()), std::min(p_ranges.size(), p_was.size()));
	now.resize(n);
	int32_t *w = now.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const int32_t was = p_was[i];
		const double reach = p_radius + (was >= 0 ? GLOW_SLACK : 0.0);
		const double dx = static_cast<double>(p_at[i].x) - p_focus.x;
		const double dy = static_cast<double>(p_at[i].y) - p_focus.y;
		int32_t state = -1;
		const Variant unit(p_units[i]);
		if (dx * dx + dy * dy <= reach * reach && p_entities.has(unit)) {
			const bool works = p_working.has(unit) && variant_to_int64(p_working[unit], 0) == 1;
			state = works ? 1 : 0;
			const double lo = p_ranges[i].x;
			const double hi = p_ranges[i].y;
			if (hi > lo) {
				const bool heard = p_temps.has(unit);
				if (heard || works) {
					const double t = heard ? variant_to_double(p_temps[unit], 0.0) : p_guess;
					state += 2 * static_cast<int32_t>(std::lround(std::min(std::max((t - lo) / (hi - lo), 0.0), 1.0) * SHARES));
				}
			}
		}
		w[i] = state;
		if (state != was) {
			changed.push_back(static_cast<int32_t>(i));
		}
	}
	Array out;
	out.push_back(changed);
	out.push_back(now);
	return out;
}

// A chunk's ore glow for a MultiMesh (transforms and custom data, 16 floats an instance; glow_layers.gd).
// p_ores: [x, y in 1/256 tile, amount, ...]; p_counts: the ore's stage_counts, richest first; p_covers: [left, top,
// right, bottom in tiles, ...] of what is built in the chunk. Custom: the picture's column (its variation, by where the
// ore lies) and row (its stage), its own share of 0 to 1, and how high over the ground its light reaches: its rocks'
// height, on a covered tile less than a belt's.
PackedFloat32Array AnimNative::glow_ore_buffer(const PackedInt32Array &p_ores, const PackedInt32Array &p_counts, const PackedFloat32Array &p_covers,
		int p_chunk_x, int p_chunk_y, int p_variations) const {
	constexpr int SIDE = 32;
	constexpr float LIE = 0.2f; // the middle of glow_layers.gd ORE_BOX over the ground
	constexpr float ROCKS_RICH = 0.36f; // the richest tile's rocks: 0.17 at their size of 1.9, and a tenth
	constexpr float ROCKS_POOR = 0.2f;
	constexpr float COVERED = 0.15f; // belts are 0.19 high at least
	bool covered[SIDE * SIDE] = {};
	const float *box = p_covers.ptr();
	for (int64_t i = 0; i + 3 < p_covers.size(); i += 4) {
		const float left = box[i] - static_cast<float>(p_chunk_x * SIDE);
		const float top = box[i + 1] - static_cast<float>(p_chunk_y * SIDE);
		const float right = box[i + 2] - static_cast<float>(p_chunk_x * SIDE);
		const float bottom = box[i + 3] - static_cast<float>(p_chunk_y * SIDE);
		for (int y = std::max(0, static_cast<int>(std::floor(top))); y < SIDE && y + 0.5f < bottom; y++) {
			for (int x = std::max(0, static_cast<int>(std::floor(left))); x < SIDE && x + 0.5f < right; x++) {
				covered[y * SIDE + x] = covered[y * SIDE + x] || (x + 0.5f > left && y + 0.5f > top);
			}
		}
	}
	const int stages = std::max(1, static_cast<int>(p_counts.size()));
	const int64_t n = p_ores.size() / 3;
	PackedFloat32Array out;
	out.resize(n * 16);
	float *w = out.ptrw();
	const int32_t *ore = p_ores.ptr();
	for (int64_t i = 0; i < n; i++, ore += 3, w += 16) {
		int row = 0;
		while (row < stages - 1 && ore[2] < p_counts[row]) {
			row++;
		}
		uint32_t h = static_cast<uint32_t>(ore[0]) * 73856093u ^ static_cast<uint32_t>(ore[1]) * 19349663u;
		h ^= h >> 13;
		h *= 0x5bd1e995u;
		h ^= h >> 15;
		const float x = static_cast<float>(ore[0]) / 256.0f;
		const float z = static_cast<float>(ore[1]) / 256.0f;
		const int tx = static_cast<int>(std::floor(x)) - p_chunk_x * SIDE;
		const int ty = static_cast<int>(std::floor(z)) - p_chunk_y * SIDE;
		const bool under = tx >= 0 && ty >= 0 && tx < SIDE && ty < SIDE && covered[ty * SIDE + tx];
		const float poor = stages > 1 ? static_cast<float>(row) / static_cast<float>(stages - 1) : 0.0f;
		const float values[16] = { 1.0f, 0.0f, 0.0f, x, 0.0f, 1.0f, 0.0f, LIE, 0.0f, 0.0f, 1.0f, z,
			static_cast<float>(h % static_cast<uint32_t>(std::max(p_variations, 1))), static_cast<float>(row),
			static_cast<float>((h >> 8) & 0xffu) / 255.0f, under ? COVERED : ROCKS_RICH + (ROCKS_POOR - ROCKS_RICH) * poor };
		std::copy(values, values + 16, w);
	}
	return out;
}

// The least and the greatest z less y of a model's points: where they stand on Factorio's screen, whose camera looks
// from 45 degrees up (glow_layers.gd).
Vector2 AnimNative::anim_screen_span(const PackedVector3Array &p_points) const {
	float lo = INFINITY;
	float hi = -INFINITY;
	const Vector3 *p = p_points.ptr();
	for (int64_t i = 0; i < p_points.size(); i++) {
		const float y = p[i].z - p[i].y;
		lo = std::min(lo, y);
		hi = std::max(hi, y);
	}
	return Vector2(lo, hi);
}

Array AnimNative::anim_place_group(int p_kind, const Array &p_keys, const PackedInt64Array &p_units,
		const PackedByteArray &p_stateful, const PackedByteArray &p_hint_sg, const Array &p_bases,
		PackedColorArray p_customs, const Dictionary &p_working, const Dictionary &p_arm_working,
		const Dictionary &p_heat_working, const Dictionary &p_world_entities, const Dictionary &p_gd_wounds,
		bool p_has_part, const String &p_part_kind, double p_part_rate, double p_part_phase,
		bool p_always, bool p_roller, bool p_scatter, bool p_upright, bool p_is_silo_door,
		int p_lit_mask, bool p_woundable, double p_time, int p_epoch,
		const Ref<MultiMesh> &p_mm, PackedFloat32Array p_buf, int p_stride, int p_custom_off) {
	int n = static_cast<int>(p_keys.size());
	MultiMesh *mm = (p_stride == 0 && p_mm.is_valid()) ? p_mm.ptr() : nullptr;
	float *buf_ptr = (p_stride > 0 && p_buf.size() >= n * p_stride) ? p_buf.ptrw() : nullptr;

	if (p_upright && p_bases.size() >= n) {
		for (int i = 0; i < n; i++) {
			Transform3D base = p_bases[i];
			if (buf_ptr != nullptr) {
				write_buf_xform(buf_ptr + i * p_stride, base);
			} else if (mm != nullptr) {
				mm->set_instance_transform(i, base);
			}
		}
	}

	if (p_customs.size() < n) {
		p_customs.resize(n);
	}
	Color *custom_ptr = p_customs.ptrw();
	const int64_t *unit_ptr = p_units.ptr();
	int unit_count = static_cast<int>(p_units.size());
	const uint8_t *sf_ptr = p_stateful.ptr();
	int sf_count = static_cast<int>(p_stateful.size());
	const uint8_t *sg_ptr = p_hint_sg.ptr();
	int sg_count = static_cast<int>(p_hint_sg.size());

	int writes_done = 0;
	if (p_kind == KIND_WORM || p_kind == KIND_TURRET || p_kind == KIND_COLLECTOR || p_kind == KIND_STILL) {
		for (int i = 0; i < n; i++) {
			Color custom = custom_ptr[i];
			Variant key = p_keys[i];
			int64_t unit = i < unit_count ? unit_ptr[i] : 0;
			uint8_t sf = i < sf_count ? sf_ptr[i] : 0;
			int32_t slot = find_anim_slot(key);
			if (p_kind == KIND_WORM) {
				if (slot >= 0 && anim_states_[static_cast<size_t>(slot)].activity >= 0.0) {
					custom.a = static_cast<float>(anim_states_[static_cast<size_t>(slot)].activity);
				} else {
					custom.a = 1.0f;
				}
			} else if (sf == 1) {
				if (slot >= 0 && anim_states_[static_cast<size_t>(slot)].motion.started) {
					custom.a = static_cast<float>(motion_glow_at(anim_states_[static_cast<size_t>(slot)].motion, p_time));
				} else {
					Variant uvar(unit);
					int64_t st_val = p_working.has(uvar) ? variant_to_int64(p_working[uvar], 0) : 0;
					custom.a = (st_val == 1) ? 1.0f : 0.0f;
				}
			}
			if (p_woundable) {
				double wval = 0.0;
				auto wit = wounds_.find(unit);
				if (wit != wounds_.end()) {
					wval = wit->second;
				} else {
					Variant uvar(unit);
					if (p_gd_wounds.has(uvar)) {
						wval = variant_to_double(p_gd_wounds[uvar], 0.0);
					}
				}
				custom.b = static_cast<float>(wval);
			}
			custom_ptr[i] = custom;
			if (buf_ptr != nullptr) {
				write_buf_custom(buf_ptr + i * p_stride + p_custom_off, custom);
			} else if (mm != nullptr) {
				mm->set_instance_custom_data(i, custom);
			}
		}
	} else {
		std::string pk = to_std_string(p_part_kind);
		for (int i = 0; i < n; i++) {
			Variant key = p_keys[i];
			int32_t slot = get_or_create_anim_slot(key);
			int64_t unit = i < unit_count ? unit_ptr[i] : 0;
			uint8_t sf = i < sf_count ? sf_ptr[i] : 0;
			uint8_t sg = i < sg_count ? sg_ptr[i] : 0;
			Color custom = write_anim_instance(slot, p_kind, unit, sf, sg, p_has_part, pk,
					p_part_rate, p_part_phase, p_always, p_roller, p_scatter, p_is_silo_door,
					p_lit_mask, p_woundable, p_working, p_arm_working, p_heat_working,
					p_world_entities, p_gd_wounds, p_time, p_epoch, writes_done);
			custom_ptr[i] = custom;
			if (buf_ptr != nullptr) {
				write_buf_custom(buf_ptr + i * p_stride + p_custom_off, custom);
			} else if (mm != nullptr) {
				mm->set_instance_custom_data(i, custom);
			}
		}
	}

	Array res;
	res.resize(3);
	res[0] = writes_done;
	res[1] = p_customs;
	res[2] = p_buf;
	return res;
}

Array AnimNative::anim_write_indices(const PackedInt32Array &p_indices, int p_kind, const Array &p_keys,
		const PackedInt64Array &p_units, const PackedByteArray &p_stateful, const PackedByteArray &p_hint_sg,
		PackedColorArray p_customs, const Dictionary &p_working, const Dictionary &p_arm_working,
		const Dictionary &p_heat_working, const Dictionary &p_world_entities, const Dictionary &p_gd_wounds,
		bool p_has_part, const String &p_part_kind, double p_part_rate, double p_part_phase,
		bool p_always, bool p_roller, bool p_scatter, bool p_is_silo_door, int p_lit_mask,
		bool p_woundable, double p_time, int p_epoch, const Ref<MultiMesh> &p_mm,
		PackedFloat32Array p_buf, int p_stride, int p_custom_off) {
	int n = static_cast<int>(p_keys.size());
	if (p_customs.size() < n) {
		p_customs.resize(n);
	}
	MultiMesh *mm = (p_stride == 0 && p_mm.is_valid()) ? p_mm.ptr() : nullptr;
	float *buf_ptr = (p_stride > 0 && p_buf.size() >= n * p_stride) ? p_buf.ptrw() : nullptr;
	Color *custom_ptr = p_customs.ptrw();
	const int64_t *unit_ptr = p_units.ptr();
	int unit_count = static_cast<int>(p_units.size());
	const uint8_t *sf_ptr = p_stateful.ptr();
	int sf_count = static_cast<int>(p_stateful.size());
	const uint8_t *sg_ptr = p_hint_sg.ptr();
	int sg_count = static_cast<int>(p_hint_sg.size());
	std::string pk = to_std_string(p_part_kind);

	int writes_done = 0;
	const int32_t *idx_ptr = p_indices.ptr();
	int m = static_cast<int>(p_indices.size());
	for (int j = 0; j < m; j++) {
		int i = idx_ptr[j];
		if (i < 0 || i >= n) {
			continue;
		}
		int32_t slot = get_or_create_anim_slot(p_keys[i]);
		int64_t unit = i < unit_count ? unit_ptr[i] : 0;
		uint8_t sf = i < sf_count ? sf_ptr[i] : 0;
		uint8_t sg = i < sg_count ? sg_ptr[i] : 0;
		Color custom = write_anim_instance(slot, p_kind, unit, sf, sg, p_has_part, pk,
				p_part_rate, p_part_phase, p_always, p_roller, p_scatter, p_is_silo_door,
				p_lit_mask, p_woundable, p_working, p_arm_working, p_heat_working,
				p_world_entities, p_gd_wounds, p_time, p_epoch, writes_done);
		custom_ptr[i] = custom;
		if (buf_ptr != nullptr) {
			write_buf_custom(buf_ptr + i * p_stride + p_custom_off, custom);
		} else if (mm != nullptr) {
			mm->set_instance_custom_data(i, custom);
		}
	}

	Array res;
	res.resize(3);
	res[0] = writes_done;
	res[1] = p_customs;
	res[2] = p_buf;
	return res;
}

PackedColorArray AnimNative::anim_step_worms(const Array &p_keys, const PackedInt64Array &p_units,
		const Array &p_bases, Array p_drawn, PackedColorArray p_customs, const Ref<MultiMesh> &p_mm,
		const Vector2 &p_focus, double p_range1, double p_range2, double p_worm_override,
		double p_delta, bool p_attacks_reported, const Dictionary &p_attack_targets,
		const Dictionary &p_gd_wounds) {
	constexpr double WORM_RISE = 1.0 / 0.024 / 60.0;
	constexpr double WORM_FOLD = 1.0 / 0.015 / 60.0;
	constexpr double WORM_START_ATTACK = 1.0 / 0.034 / 60.0;
	constexpr double WORM_END_ATTACK = 1.0 / 0.016 / 60.0;
	constexpr double WORM_HOLD = 6.0;
	constexpr double WORM_TURN = 8.0;
	constexpr int WORM_RAISED = 12; // docs/PROTOCOL.md, "Machine status and speed"

	int n = static_cast<int>(p_keys.size());
	if (p_drawn.size() != n) {
		Transform3D zero_xf(Basis::from_scale(Vector3(0.0f, 0.0f, 0.0f)), Vector3(0.0f, 0.0f, 0.0f));
		p_drawn.resize(n);
		for (int i = 0; i < n; i++) {
			p_drawn[i] = zero_xf;
		}
	}
	if (p_customs.size() < n) {
		p_customs.resize(n);
	}
	MultiMesh *mm = p_mm.is_valid() ? p_mm.ptr() : nullptr;
	Color *custom_ptr = p_customs.ptrw();
	const int64_t *unit_ptr = p_units.ptr();
	int unit_count = static_cast<int>(p_units.size());

	for (int i = 0; i < n; i++) {
		int32_t slot = get_or_create_anim_slot(p_keys[i]);
		AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
		Transform3D base = p_bases[i];
		Vector2 at(base.origin.x, base.origin.z);
		double d = at.distance_to(p_focus);
		int64_t unit = i < unit_count ? unit_ptr[i] : 0;

		bool has_aim = false;
		Vector2 aim;
		if (p_attacks_reported) {
			Variant uvar(unit);
			if (p_attack_targets.has(uvar)) {
				Variant t = p_attack_targets[uvar];
				if (t.get_type() == Variant::VECTOR3) {
					Vector3 tv = t;
					aim = Vector2(tv.x, tv.z);
					has_aim = true;
					st.idle_timer = WORM_HOLD;
				}
			}
		} else if (d <= p_range1) {
			aim = p_focus;
			has_aim = true;
		}
		st.idle_timer = std::max(st.idle_timer - p_delta, 0.0);
		int status = 255;
		if (!worm_states_.is_empty()) {
			const int64_t told = worm_states_.get(unit, 255);
			status = static_cast<int>(told & 255);
		}
		double goal = 0.0;
		if (has_aim) {
			goal = 2.0;
		} else if (status != 255 ? status == WORM_RAISED : d <= p_range2 || st.idle_timer > 0.0) {
			goal = 1.0;
		}
		if (p_worm_override >= 0.0) {
			goal = p_worm_override;
		}
		if (st.activity < 0.0) {
			st.activity = std::min(goal, 1.0);
		}
		double seconds = WORM_RISE;
		if (st.activity > 1.0 || goal > 1.0) {
			seconds = goal > st.activity ? WORM_START_ATTACK : WORM_END_ATTACK;
		} else if (goal < st.activity) {
			seconds = WORM_FOLD;
		}
		st.activity = gd_move_toward(st.activity, goal, p_delta / seconds);
		if (has_aim) {
			double want = std::atan2(-(static_cast<double>(aim.x) - static_cast<double>(at.x)),
					-(static_cast<double>(aim.y) - static_cast<double>(at.y)))
					- static_cast<double>(base.basis.get_euler().y);
			double diff = gd_wrapf(want - st.yaw, -Math_PI, Math_PI);
			st.yaw += gd_clamp(diff, -WORM_TURN * p_delta, WORM_TURN * p_delta);
		}
		Transform3D xf = base * Transform3D(Basis(Vector3(0.0f, 1.0f, 0.0f), static_cast<real_t>(st.yaw)), Vector3(0.0f, 0.0f, 0.0f));
		Transform3D prev = p_drawn[i];
		if (prev != xf) {
			p_drawn[i] = xf;
			if (mm != nullptr) {
				mm->set_instance_transform(i, xf);
			}
		}
		Color custom = custom_ptr[i];
		double wound = 0.0;
		auto wit = wounds_.find(unit);
		if (wit != wounds_.end()) {
			wound = wit->second;
		} else {
			Variant uvar(unit);
			if (p_gd_wounds.has(uvar)) {
				wound = variant_to_double(p_gd_wounds[uvar], 0.0);
			}
		}
		if (custom.a != static_cast<float>(st.activity) || custom.b != static_cast<float>(wound)) {
			custom.a = static_cast<float>(st.activity);
			custom.b = static_cast<float>(wound);
			custom_ptr[i] = custom;
			if (mm != nullptr) {
				mm->set_instance_custom_data(i, custom);
			}
		}
	}
	return p_customs;
}

Array AnimNative::anim_step_gates(const Array &p_keys, const PackedInt64Array &p_units,
		const Array &p_bases, const PackedByteArray &p_stateful, PackedColorArray p_customs,
		const Ref<MultiMesh> &p_mm, const Dictionary &p_working, const String &p_part_kind,
		double p_part_rate, double p_part_phase, double p_time, int p_epoch,
		const Vector2 &p_me, bool p_gate_guess, bool p_do_look, const PackedByteArray &p_near_flags,
		bool p_woundable, const Dictionary &p_gd_wounds) {
	constexpr double GATE_REACH = 2.5;
	int n = static_cast<int>(p_keys.size());
	if (p_customs.size() < n) {
		p_customs.resize(n);
	}
	MultiMesh *mm = p_mm.is_valid() ? p_mm.ptr() : nullptr;
	Color *custom_ptr = p_customs.ptrw();
	const int64_t *unit_ptr = p_units.ptr();
	int unit_count = static_cast<int>(p_units.size());
	const uint8_t *sf_ptr = p_stateful.ptr();
	int sf_count = static_cast<int>(p_stateful.size());
	const uint8_t *near_ptr = p_near_flags.ptr();
	int near_count = static_cast<int>(p_near_flags.size());
	std::string pk = to_std_string(p_part_kind);
	const Dictionary empty_dict;

	int writes_done = 0;
	for (int i = 0; i < n; i++) {
		int32_t slot = get_or_create_anim_slot(p_keys[i]);
		AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
		int64_t unit = i < unit_count ? unit_ptr[i] : 0;
		uint8_t sf = i < sf_count ? sf_ptr[i] : 0;

		if (unit > 0 && !p_gate_guess) {
			Variant uvar(unit);
			if (p_working.has(uvar)) {
				int64_t gstate = variant_to_int64(p_working[uvar], 0);
				bool open = (gstate == GATE_OPENING || gstate == GATE_OPENED);
				auto it = st.lin.find(pk);
				if (it == st.lin.end()) {
					it = st.lin.emplace(pk, LinState{ p_time, 0.0, false }).first;
				}
				if (gstate == GATE_OPENED || gstate == GATE_CLOSED) {
					if (it->second.open != open) {
						it->second = LinState{ p_time, open ? p_part_phase : 0.0, open };
						Color c = write_anim_instance(slot, KIND_GATE, unit, sf, 0, true, pk, p_part_rate,
								p_part_phase, false, false, false, false, 0, p_woundable, p_working,
								empty_dict, empty_dict, empty_dict, p_gd_wounds, p_time, p_epoch, writes_done);
						custom_ptr[i] = c;
						if (mm != nullptr) {
							mm->set_instance_custom_data(i, c);
						}
					}
				} else if (it->second.open != open) {
					it->second.amount = lin_amount(it->second, p_part_rate, p_part_phase, p_time);
					it->second.at = p_time;
					it->second.open = open;
					Color c = write_anim_instance(slot, KIND_GATE, unit, sf, 0, true, pk, p_part_rate,
							p_part_phase, false, false, false, false, 0, p_woundable, p_working,
							empty_dict, empty_dict, empty_dict, p_gd_wounds, p_time, p_epoch, writes_done);
					custom_ptr[i] = c;
					if (mm != nullptr) {
						mm->set_instance_custom_data(i, c);
					}
				}
				continue;
			}
		}

		Transform3D base = p_bases[i];
		Vector2 at(base.origin.x, base.origin.z);
		if (p_do_look && i < near_count) {
			st.has_target = true;
			st.target_val = (near_ptr[i] != 0);
		}
		bool want_open = (at.distance_to(p_me) <= static_cast<real_t>(GATE_REACH)) || (st.has_target && st.target_val);
		auto it = st.lin.find(pk);
		if (it == st.lin.end()) {
			it = st.lin.emplace(pk, LinState{ p_time, 0.0, false }).first;
		}
		if (it->second.open != want_open) {
			it->second.amount = lin_amount(it->second, p_part_rate, p_part_phase, p_time);
			it->second.at = p_time;
			it->second.open = want_open;
			Color c = write_anim_instance(slot, KIND_GATE, unit, sf, 0, true, pk, p_part_rate,
					p_part_phase, false, false, false, false, 0, p_woundable, p_working,
					empty_dict, empty_dict, empty_dict, p_gd_wounds, p_time, p_epoch, writes_done);
			custom_ptr[i] = c;
			if (mm != nullptr) {
				mm->set_instance_custom_data(i, c);
			}
		}
	}

	Array res;
	res.resize(2);
	res[0] = writes_done;
	res[1] = p_customs;
	return res;
}

Array AnimNative::anim_step_roboports(const Array &p_keys, const PackedInt64Array &p_units,
		const PackedByteArray &p_stateful, PackedColorArray p_customs, const Ref<MultiMesh> &p_mm,
		const Dictionary &p_working, const String &p_part_kind, double p_part_rate, double p_part_phase,
		double p_time, int p_epoch, double p_look_threshold, const PackedByteArray &p_near_flags,
		const PackedByteArray &p_looked_now, bool p_woundable, const Dictionary &p_gd_wounds) {
	int n = static_cast<int>(p_keys.size());
	if (p_customs.size() < n) {
		p_customs.resize(n);
	}
	MultiMesh *mm = p_mm.is_valid() ? p_mm.ptr() : nullptr;
	Color *custom_ptr = p_customs.ptrw();
	const int64_t *unit_ptr = p_units.ptr();
	int unit_count = static_cast<int>(p_units.size());
	const uint8_t *sf_ptr = p_stateful.ptr();
	int sf_count = static_cast<int>(p_stateful.size());
	const uint8_t *near_ptr = p_near_flags.ptr();
	int near_count = static_cast<int>(p_near_flags.size());
	const uint8_t *lk_ptr = p_looked_now.ptr();
	int lk_count = static_cast<int>(p_looked_now.size());
	std::string pk = to_std_string(p_part_kind);
	const Dictionary empty_dict;

	int writes_done = 0;
	for (int i = 0; i < n; i++) {
		int32_t slot = get_or_create_anim_slot(p_keys[i]);
		AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
		if (p_time - st.looked >= p_look_threshold && i < lk_count && lk_ptr[i] != 0) {
			st.looked = p_time;
			st.has_target = true;
			st.target_val = (i < near_count && near_ptr[i] != 0);
		}
		bool want_open = st.has_target && st.target_val;
		auto it = st.lin.find(pk);
		if (it == st.lin.end()) {
			it = st.lin.emplace(pk, LinState{ p_time, 0.0, false }).first;
		}
		if (it->second.open != want_open) {
			it->second.amount = lin_amount(it->second, p_part_rate, p_part_phase, p_time);
			it->second.at = p_time;
			it->second.open = want_open;
			int64_t unit = i < unit_count ? unit_ptr[i] : 0;
			uint8_t sf = i < sf_count ? sf_ptr[i] : 0;
			Color c = write_anim_instance(slot, KIND_ROBOPORT, unit, sf, 0, true, pk, p_part_rate,
					p_part_phase, false, false, false, false, 0, p_woundable, p_working,
					empty_dict, empty_dict, empty_dict, p_gd_wounds, p_time, p_epoch, writes_done);
			custom_ptr[i] = c;
			if (mm != nullptr) {
				mm->set_instance_custom_data(i, c);
			}
		}
	}

	Array res;
	res.resize(2);
	res[0] = writes_done;
	res[1] = p_customs;
	return res;
}

Array AnimNative::anim_step_hatches(const Array &p_keys, const PackedInt64Array &p_units,
		const PackedByteArray &p_stateful, PackedColorArray p_customs, const Ref<MultiMesh> &p_mm,
		const Dictionary &p_working, const String &p_part_kind, double p_part_rate, double p_part_phase,
		double p_time, int p_epoch, const PackedByteArray &p_open_flags, bool p_woundable,
		const Dictionary &p_gd_wounds) {
	int n = static_cast<int>(p_keys.size());
	if (p_customs.size() < n) {
		p_customs.resize(n);
	}
	MultiMesh *mm = p_mm.is_valid() ? p_mm.ptr() : nullptr;
	Color *custom_ptr = p_customs.ptrw();
	const int64_t *unit_ptr = p_units.ptr();
	int unit_count = static_cast<int>(p_units.size());
	const uint8_t *sf_ptr = p_stateful.ptr();
	int sf_count = static_cast<int>(p_stateful.size());
	const uint8_t *open_ptr = p_open_flags.ptr();
	int open_count = static_cast<int>(p_open_flags.size());
	std::string pk = to_std_string(p_part_kind);
	const Dictionary empty_dict;

	int writes_done = 0;
	for (int i = 0; i < n; i++) {
		int32_t slot = get_or_create_anim_slot(p_keys[i]);
		AnimEntityState &st = anim_states_[static_cast<size_t>(slot)];
		bool want_open = (i < open_count && open_ptr[i] != 0);
		auto it = st.lin.find(pk);
		if (it == st.lin.end()) {
			it = st.lin.emplace(pk, LinState{ p_time, 0.0, false }).first;
		}
		if (it->second.open != want_open) {
			it->second.amount = lin_amount(it->second, p_part_rate, p_part_phase, p_time);
			it->second.at = p_time;
			it->second.open = want_open;
			int64_t unit = i < unit_count ? unit_ptr[i] : 0;
			uint8_t sf = i < sf_count ? sf_ptr[i] : 0;
			Color c = write_anim_instance(slot, KIND_HATCH, unit, sf, 0, true, pk, p_part_rate,
					p_part_phase, false, false, false, false, 0, p_woundable, p_working,
					empty_dict, empty_dict, empty_dict, p_gd_wounds, p_time, p_epoch, writes_done);
			custom_ptr[i] = c;
			if (mm != nullptr) {
				mm->set_instance_custom_data(i, c);
			}
		}
	}

	Array res;
	res.resize(2);
	res[0] = writes_done;
	res[1] = p_customs;
	return res;
}

PackedInt64Array AnimNative::anim_cleanup_all(const Dictionary &p_entities, Array p_state_keys,
		Dictionary p_states, Dictionary p_wounds, Dictionary p_wound_groups) {
	PackedInt64Array removed;
	// 1. Native anim states
	int32_t i = 0;
	while (i < static_cast<int32_t>(active_anim_slots_.size())) {
		int32_t slot = active_anim_slots_[static_cast<size_t>(i)];
		Variant key = anim_states_[static_cast<size_t>(slot)].key;
		if (!p_entities.has(key)) {
			if (key.get_type() == Variant::INT) {
				removed.push_back(static_cast<int64_t>(key));
			}
			erase_anim_slot(slot);
		} else {
			i++;
		}
	}
	// 2. GDScript _states / _state_keys if populated (e.g. via _state(key))
	if (!p_states.is_empty()) {
		Array keys = p_states.keys();
		int kn = static_cast<int>(keys.size());
		for (int k = 0; k < kn; k++) {
			Variant key = keys[k];
			if (!p_entities.has(key)) {
				p_states.erase(key);
				if (key.get_type() == Variant::INT) {
					removed.push_back(static_cast<int64_t>(key));
				}
			}
		}
	}
	if (p_state_keys.size() != p_states.size()) {
		p_state_keys.clear();
		Array kept = p_states.keys();
		for (int k = 0; k < static_cast<int>(kept.size()); k++) {
			p_state_keys.append(kept[k]);
		}
	}
	// 3. Wounds & wound groups
	for (auto wit = wounds_.begin(); wit != wounds_.end();) {
		if (!p_entities.has(Variant(wit->first))) {
			wit = wounds_.erase(wit);
		} else {
			++wit;
		}
	}
	if (!p_wounds.is_empty()) {
		Array wkeys = p_wounds.keys();
		for (int k = 0; k < static_cast<int>(wkeys.size()); k++) {
			if (!p_entities.has(wkeys[k])) {
				p_wounds.erase(wkeys[k]);
			}
		}
	}
	if (!p_wound_groups.is_empty()) {
		Array gkeys = p_wound_groups.keys();
		for (int k = 0; k < static_cast<int>(gkeys.size()); k++) {
			if (!p_entities.has(gkeys[k])) {
				p_wound_groups.erase(gkeys[k]);
			}
		}
	}
	return removed;
}

Array AnimNative::anim_sweep_some(const Dictionary &p_entities, Array p_state_keys, Dictionary p_states,
		Dictionary p_wounds, Dictionary p_wound_groups, int p_sweep_at, int p_sweep_stage,
		Array p_sweep_wounds, Array p_sweep_wound_groups, int p_usec) {
	PackedInt64Array removed;
	auto make_ret = [&](bool going, int at, int stage) {
		Array out;
		out.resize(4);
		out[0] = going;
		out[1] = at;
		out[2] = stage;
		out[3] = removed;
		return out;
	};
	if (p_sweep_at < 0) {
		return make_ret(false, -1, 0);
	}
	Time *time_api = Time::get_singleton();
	uint64_t t0 = time_api->get_ticks_usec();
	int n = 0;

	if (p_sweep_stage == 0) {
		int i = p_sweep_at;
		while (i < static_cast<int>(p_state_keys.size())) {
			Variant key = p_state_keys[i];
			if (!p_entities.has(key)) {
				p_states.erase(key);
				int32_t slot = find_anim_slot(key);
				if (slot >= 0) {
					erase_anim_slot(slot);
				}
				if (key.get_type() == Variant::INT) {
					removed.push_back(static_cast<int64_t>(key));
				}
				int last_idx = static_cast<int>(p_state_keys.size()) - 1;
				p_state_keys[i] = p_state_keys[last_idx];
				p_state_keys.pop_back();
			} else {
				i++;
			}
			n++;
			if (p_usec > 0 && (n & 15) == 0 && static_cast<int>(time_api->get_ticks_usec() - t0) >= p_usec) {
				return make_ret(true, i, 0);
			}
		}
		p_sweep_stage = 1;
		native_sweep_idx_ = 0;
	}

	if (p_sweep_stage == 1) {
		while (native_sweep_idx_ < static_cast<int32_t>(active_anim_slots_.size())) {
			int32_t slot = active_anim_slots_[static_cast<size_t>(native_sweep_idx_)];
			Variant key = anim_states_[static_cast<size_t>(slot)].key;
			if (!p_entities.has(key)) {
				if (!p_states.has(key) && key.get_type() == Variant::INT) {
					removed.push_back(static_cast<int64_t>(key));
				}
				erase_anim_slot(slot);
			} else {
				native_sweep_idx_++;
			}
			n++;
			if (p_usec > 0 && (n & 15) == 0 && static_cast<int>(time_api->get_ticks_usec() - t0) >= p_usec) {
				return make_ret(true, 0, 1);
			}
		}
		p_sweep_stage = 2;
		p_sweep_wounds.clear();
		Array wk = p_wounds.keys();
		for (int k = 0; k < static_cast<int>(wk.size()); k++) {
			p_sweep_wounds.append(wk[k]);
		}
		p_sweep_wound_groups.clear();
		Array gk = p_wound_groups.keys();
		for (int k = 0; k < static_cast<int>(gk.size()); k++) {
			p_sweep_wound_groups.append(gk[k]);
		}
	}

	while (!p_sweep_wounds.is_empty()) {
		Variant unit_var = p_sweep_wounds.pop_back();
		if (!p_entities.has(unit_var)) {
			p_wounds.erase(unit_var);
			wounds_.erase(variant_to_int64(unit_var, 0));
		}
		n++;
		if (p_usec > 0 && (n & 15) == 0 && static_cast<int>(time_api->get_ticks_usec() - t0) >= p_usec) {
			return make_ret(true, 0, 2);
		}
	}
	while (!p_sweep_wound_groups.is_empty()) {
		Variant unit_var = p_sweep_wound_groups.pop_back();
		if (!p_entities.has(unit_var)) {
			p_wound_groups.erase(unit_var);
		}
		n++;
		if (p_usec > 0 && (n & 15) == 0 && static_cast<int>(time_api->get_ticks_usec() - t0) >= p_usec) {
			return make_ret(true, 0, 2);
		}
	}
	for (auto wit = wounds_.begin(); wit != wounds_.end();) {
		if (!p_entities.has(Variant(wit->first))) {
			wit = wounds_.erase(wit);
		} else {
			++wit;
		}
	}
	return make_ret(false, -1, 0);
}

// =================================================================================================
// turrets.gd
// =================================================================================================

int32_t AnimNative::find_turret(int64_t unit) const {
	auto it = turret_map_.find(unit);
	return it != turret_map_.end() ? it->second : -1;
}

int32_t AnimNative::get_or_create_turret(int64_t unit) {
	int32_t idx = find_turret(unit);
	if (idx >= 0) {
		return idx;
	}
	if (!free_turret_slots_.empty()) {
		idx = free_turret_slots_.back();
		free_turret_slots_.pop_back();
		turrets_[static_cast<size_t>(idx)] = TurretEntry();
	} else {
		idx = static_cast<int32_t>(turrets_.size());
		turrets_.emplace_back();
	}
	TurretEntry &st = turrets_[static_cast<size_t>(idx)];
	st.used = true;
	st.unit = unit;
	turret_map_[unit] = idx;
	return idx;
}

void AnimNative::turret_clear() {
	turret_map_.clear();
	turrets_.clear();
	free_turret_slots_.clear();
}

void AnimNative::turret_forget(int64_t p_unit) {
	int32_t idx = find_turret(p_unit);
	if (idx < 0) {
		return;
	}
	turret_map_.erase(p_unit);
	turrets_[static_cast<size_t>(idx)] = TurretEntry();
	free_turret_slots_.push_back(idx);
}

int AnimNative::turret_count() const {
	return static_cast<int>(turret_map_.size());
}

bool AnimNative::turret_has(int64_t p_unit) const {
	return find_turret(p_unit) >= 0;
}

void AnimNative::turret_register_cfg(const String &p_name, double p_rot, double p_prep, double p_fold,
		double p_cooldown, bool p_omni, bool p_relative, bool p_vehicle, bool p_torso,
		bool p_is_artillery, double p_drop, double p_back, double p_squeeze, double p_pitch,
		double p_recoil_dist, double p_recoil_time) {
	TurretCfg cfg;
	cfg.rot = p_rot;
	cfg.prep = p_prep;
	cfg.fold = p_fold;
	cfg.cooldown = p_cooldown;
	cfg.omni = p_omni;
	cfg.relative = p_relative;
	cfg.vehicle = p_vehicle;
	cfg.torso = p_torso;
	cfg.is_artillery = p_is_artillery;
	cfg.drop = p_drop;
	cfg.back = p_back;
	cfg.squeeze = p_squeeze;
	cfg.pitch = p_pitch;
	cfg.recoil_dist = p_recoil_dist;
	cfg.recoil_time = p_recoil_time;
	turret_cfgs_[to_std_string(p_name)] = cfg;
}

void AnimNative::turret_set_proto(int64_t p_unit, const String &p_name, bool p_vehicle) {
	int32_t idx = get_or_create_turret(p_unit);
	TurretEntry &st = turrets_[static_cast<size_t>(idx)];
	std::string nm = to_std_string(p_name);
	st.name = nm;
	auto cit = turret_cfgs_.find(nm);
	if (cit != turret_cfgs_.end()) {
		st.cfg = cit->second;
	} else {
		auto git = turret_cfgs_.find("gun-turret");
		if (git != turret_cfgs_.end()) {
			st.cfg = git->second;
		}
	}
	st.cfg_set = true;
	st.vehicle = p_vehicle || st.cfg.vehicle;
	if (st.cfg.prep <= 0.0) {
		st.fold = 1.0;
	}
}

PackedInt64Array AnimNative::turret_handle_states(const Array &p_list, double p_clock,
		bool p_ammo_fire_guard, double p_target_hold, double p_fold_delay,
		double p_report_seconds, int p_max_queued) {
	PackedInt64Array touched;
	int n = static_cast<int>(p_list.size());
	for (int i = 0; i < n; i++) {
		Variant rv = p_list[i];
		if (rv.get_type() != Variant::ARRAY) {
			continue;
		}
		Array rec = rv;
		if (rec.size() < 4) {
			continue;
		}
		int64_t unit = variant_to_int64(rec[0], 0);
		int32_t idx = get_or_create_turret(unit);
		TurretEntry &st = turrets_[static_cast<size_t>(idx)];
		st.heard = p_clock;
		st.goal = static_cast<double>(variant_to_int64(rec[1], 0)) / 1000.0;
		if (!st.seen) {
			st.yaw = st.goal;
			st.seen = true;
		}
		int gun_val = static_cast<int>(variant_to_int64(rec[3], 0));
		st.gun = gun_val > 1 ? gun_val : 1;
		bool has_target = rec.size() >= 6;
		if (has_target) {
			double tx = static_cast<double>(variant_to_int64(rec[4], 0)) / 256.0;
			double ty = static_cast<double>(variant_to_int64(rec[5], 0)) / 256.0;
			st.target = Vector3(static_cast<real_t>(tx), 0.45f, static_cast<real_t>(ty));
			st.target_seen = p_clock;
		}
		int raw_shots = static_cast<int>(variant_to_int64(rec[2], 0));
		if (p_ammo_fire_guard && raw_shots > 0 && !has_target) {
			bool target_recent = (p_clock - st.target_seen) <= (p_target_hold + p_fold_delay);
			bool is_vehicle = st.vehicle || gun_val > 0;
			bool never_targets = st.cfg_set && st.cfg.is_artillery;
			if (!target_recent && !never_targets && (!is_vehicle || raw_shots > 4)) {
				raw_shots = 0;
			}
		}
		int qn = std::min(raw_shots, p_max_queued);
		double denom = std::max(1.0, static_cast<double>(qn));
		for (int s = 0; s < qn; s++) {
			if (static_cast<int>(st.shots.size()) >= p_max_queued) {
				break;
			}
			st.shots.push_back(p_clock + p_report_seconds * static_cast<double>(s) / denom);
		}
		touched.push_back(unit);
	}
	return touched;
}

void AnimNative::turret_handle_fire(int64_t p_unit, const Vector3 &p_target, double p_clock) {
	int32_t idx = find_turret(p_unit);
	if (idx < 0) {
		return;
	}
	TurretEntry &st = turrets_[static_cast<size_t>(idx)];
	st.target = p_target;
	st.target_seen = p_clock;
}

uint8_t AnimNative::advance_turret_entry(TurretEntry &st, double delta, double clock, double base_turns) {
	constexpr double TARGET_HOLD = 0.4;
	constexpr double FOLD_DELAY = 0.5;
	constexpr double CATCH_UP = 1.3;

	uint8_t ev = 0;
	bool wants = (clock - st.target_seen < TARGET_HOLD) || !st.shots.empty();
	bool idle_omni = st.cfg.omni && !wants && std::abs(gd_wrapf(st.goal, -0.5, 0.5)) < 0.002;
	if (idle_omni && (st.fold <= 0.001 || st.cfg.prep <= 0.0)) {
		st.yaw = gd_wrapf(base_turns, 0.0, 1.0);
	} else {
		double goal = idle_omni ? gd_wrapf(base_turns, 0.0, 1.0) : st.goal;
		double rate = st.cfg.rot * 60.0 * delta * CATCH_UP;
		double diff = gd_wrapf(goal - st.yaw, -0.5, 0.5);
		st.yaw = gd_wrapf(st.yaw + gd_clamp(diff, -rate, rate), 0.0, 1.0);
	}
	st.since_shot += delta;
	if (st.cfg.prep <= 0.0) {
		st.fold = 1.0;
		return ev;
	}
	if (wants) {
		if (st.fold <= 0.0) {
			ev |= 1; // up sound
		}
		st.fold = std::min(1.0, st.fold + st.cfg.prep * 60.0 * delta);
	} else if (clock - st.target_seen > TARGET_HOLD + FOLD_DELAY && st.fold > 0.0) {
		if (st.fold >= 1.0) {
			ev |= 2; // down sound
		}
		st.fold = std::max(0.0, st.fold - st.cfg.fold * 60.0 * delta);
	}
	return ev;
}

Transform3D AnimNative::compute_turret_pose(double yaw, double fold, const Transform3D &pivot,
		const Transform3D &pivot_inv, const Vector3 &size, bool head_front_left,
		double drop, double back, double squeeze, double pitch, double recoil_dist,
		double recoil_time, double since_shot) {
	double f = 1.0 - fold;
	f = f * f * (3.0 - 2.0 * f);
	Vector3 offset(0.0f, static_cast<real_t>(drop * size.y * f), static_cast<real_t>(back * size.z * f));
	if (recoil_dist > 0.0 && since_shot < recoil_time) {
		double k = 1.0 - since_shot / recoil_time;
		offset.z += static_cast<real_t>(recoil_dist * k * k);
	}
	Basis aim = Basis(Vector3(0.0f, 1.0f, 0.0f), static_cast<real_t>(yaw))
			* Basis(Vector3(1.0f, 0.0f, 0.0f), static_cast<real_t>(pitch * f));
	if (squeeze != 1.0) {
		aim *= Basis::from_scale(Vector3(static_cast<real_t>(1.0 + (squeeze - 1.0) * f), 1.0f, 1.0f));
	}
	Basis basis = head_front_left ? (aim * Basis(Vector3(0.0f, 1.0f, 0.0f), static_cast<real_t>(-Math_PI / 2.0))) : aim;
	Transform3D moved(basis, aim.xform(offset));
	return pivot * moved * pivot_inv;
}

Transform3D AnimNative::turret_pose(double p_yaw, double p_fold, const Transform3D &p_pivot,
		const Transform3D &p_pivot_inv, const Vector3 &p_size, bool p_head_front_left,
		double p_drop, double p_back, double p_squeeze, double p_pitch,
		double p_recoil_dist, double p_recoil_time, double p_since_shot) const {
	return compute_turret_pose(p_yaw, p_fold, p_pivot, p_pivot_inv, p_size, p_head_front_left,
			p_drop, p_back, p_squeeze, p_pitch, p_recoil_dist, p_recoil_time, p_since_shot);
}

Array AnimNative::turret_step_one(int64_t p_unit, const String &p_model, const Transform3D &p_base,
		const Transform3D &p_pivot, const Transform3D &p_pivot_inv, const Vector3 &p_size,
		bool p_head_front_left, const Vector3 &p_muzzle_local, double p_delta, double p_clock) {
	constexpr double TARGET_HOLD = 0.4;
	std::string nm = to_std_string(p_model);
	auto cit = turret_cfgs_.find(nm);
	if (cit == turret_cfgs_.end()) {
		cit = turret_cfgs_.find("gun-turret");
	}
	TurretCfg def_cfg = (cit != turret_cfgs_.end()) ? cit->second : TurretCfg();

	int32_t idx = p_unit > 0 ? find_turret(p_unit) : -1;
	if (idx < 0) {
		double idle_fold = (def_cfg.prep == 0.0) ? 1.0 : 0.0;
		Transform3D xf = compute_turret_pose(0.0, idle_fold, p_pivot, p_pivot_inv, p_size, p_head_front_left,
				def_cfg.drop, def_cfg.back, def_cfg.squeeze, def_cfg.pitch, def_cfg.recoil_dist,
				def_cfg.recoil_time, 100.0);
		Array out;
		out.resize(2);
		out[0] = xf;
		out[1] = 0;
		return out;
	}

	TurretEntry &st = turrets_[static_cast<size_t>(idx)];
	double base_turns = -static_cast<double>(p_base.basis.get_euler().y) / Math_TAU;
	if (!st.cfg_set) {
		st.name = nm;
		st.cfg = def_cfg;
		st.cfg_set = true;
		st.vehicle = st.cfg.vehicle;
		if (st.cfg.prep == 0.0) {
			st.fold = 1.0;
		}
		if (st.cfg.omni && (p_clock - st.target_seen >= TARGET_HOLD) && st.shots.empty()
				&& std::abs(gd_wrapf(st.goal, -0.5, 0.5)) < 0.002) {
			st.yaw = gd_wrapf(base_turns, 0.0, 1.0);
		}
	}
	uint8_t ev = advance_turret_entry(st, p_delta, p_clock, base_turns);
	double local_yaw = st.cfg.relative ? (-st.yaw * Math_TAU) : (-(st.yaw - base_turns) * Math_TAU);
	Transform3D xf = compute_turret_pose(local_yaw, st.fold, p_pivot, p_pivot_inv, p_size, p_head_front_left,
			st.cfg.drop, st.cfg.back, st.cfg.squeeze, st.cfg.pitch, st.cfg.recoil_dist,
			st.cfg.recoil_time, st.since_shot);
	Transform3D world = p_base * xf;
	st.at = Vector2(p_base.origin.x, p_base.origin.z);
	st.muzzle = world.xform(p_muzzle_local);
	Vector3 front_local = p_head_front_left ? Vector3(-1.0f, 0.0f, 0.0f) : Vector3(0.0f, 0.0f, -1.0f);
	st.forward = world.basis.xform(front_local).normalized();
	if (!st.shots.empty() && st.fold >= 1.0 && st.shots[0] <= p_clock) {
		ev |= 4; // fire_due
	}
	Array out;
	out.resize(2);
	out[0] = xf;
	out[1] = static_cast<int>(ev);
	return out;
}

PackedInt64Array AnimNative::turrets_step_group(const PackedInt64Array &p_units, const Array &p_bases,
		Array p_drawn, const Ref<MultiMesh> &p_mm, const String &p_model, const Transform3D &p_pivot,
		const Transform3D &p_pivot_inv, const Vector3 &p_size, bool p_head_front_left,
		const Vector3 &p_muzzle_local, double p_delta, double p_clock, const Vector3 &p_clip, Array p_colors) {
	constexpr double TARGET_HOLD = 0.4;
	int n = static_cast<int>(p_units.size());
	if (p_drawn.size() != n) {
		Transform3D zero_xf(Basis::from_scale(Vector3(0.0f, 0.0f, 0.0f)), Vector3(0.0f, 0.0f, 0.0f));
		p_drawn.resize(n);
		for (int i = 0; i < n; i++) {
			p_drawn[i] = zero_xf;
		}
	}

	std::string nm = to_std_string(p_model);
	auto cit = turret_cfgs_.find(nm);
	if (cit == turret_cfgs_.end()) {
		cit = turret_cfgs_.find("gun-turret");
	}
	TurretCfg def_cfg = (cit != turret_cfgs_.end()) ? cit->second : TurretCfg();
	double idle_fold = (def_cfg.prep == 0.0) ? 1.0 : 0.0;
	// Clip times in seconds: ready pose, end of repeatable action, full duration.
	const bool baked = p_clip.x > 0 && p_clip.y > p_clip.x && p_clip.z >= p_clip.y;
	Transform3D idle_xf = baked ? Transform3D() : compute_turret_pose(0.0, idle_fold, p_pivot, p_pivot_inv, p_size, p_head_front_left,
			def_cfg.drop, def_cfg.back, def_cfg.squeeze, def_cfg.pitch, def_cfg.recoil_dist,
			def_cfg.recoil_time, 100.0);
	Vector3 front_local = p_head_front_left ? Vector3(-1.0f, 0.0f, 0.0f) : Vector3(0.0f, 0.0f, -1.0f);

	MultiMesh *mm = p_mm.is_valid() ? p_mm.ptr() : nullptr;
	const int64_t *unit_ptr = p_units.ptr();
	PackedInt64Array events;

	for (int i = 0; i < n; i++) {
		int64_t unit = unit_ptr[i];
		Transform3D base = p_bases[i];
		int32_t idx = unit > 0 ? find_turret(unit) : -1;
		Transform3D world_xf;
		double clip_time = 0.0;
		float clip_yaw = 0.0f;
		if (idx < 0) {
			world_xf = base * idle_xf;
		} else {
			TurretEntry &st = turrets_[static_cast<size_t>(idx)];
			double base_turns = -static_cast<double>(base.basis.get_euler().y) / Math_TAU;
			if (!st.cfg_set) {
				st.name = nm;
				st.cfg = def_cfg;
				st.cfg_set = true;
				st.vehicle = st.cfg.vehicle;
				if (st.cfg.prep == 0.0) {
					st.fold = 1.0;
				}
				if (st.cfg.omni && (p_clock - st.target_seen >= TARGET_HOLD) && st.shots.empty()
						&& std::abs(gd_wrapf(st.goal, -0.5, 0.5)) < 0.002) {
					st.yaw = gd_wrapf(base_turns, 0.0, 1.0);
				}
			}
			uint8_t ev = advance_turret_entry(st, p_delta, p_clock, base_turns);
			double local_yaw = st.cfg.relative ? (-st.yaw * Math_TAU) : (-(st.yaw - base_turns) * Math_TAU);
			// The authored bones already provide the vertical motion. Rotate only once.
			Transform3D xf = baked ? Transform3D(Basis(Vector3(0, 1, 0), local_yaw), Vector3())
					: compute_turret_pose(local_yaw, st.fold, p_pivot, p_pivot_inv, p_size, p_head_front_left,
					st.cfg.drop, st.cfg.back, st.cfg.squeeze, st.cfg.pitch, st.cfg.recoil_dist,
					st.cfg.recoil_time, st.since_shot);
			if (baked) {
				clip_yaw = static_cast<float>(local_yaw);
				clip_time = p_clip.x * st.fold;
				// The event dispatcher resets since_shot for every visual pulse.
				if (st.fold >= 1.0 && st.since_shot >= 0 && st.since_shot < p_clip.y - p_clip.x) {
					clip_time += st.since_shot;
				}
			}
			world_xf = base * xf;
			st.at = Vector2(base.origin.x, base.origin.z);
			st.muzzle = world_xf.xform(p_muzzle_local);
			st.forward = world_xf.basis.xform(front_local).normalized();
			if (!st.shots.empty() && st.fold >= 1.0 && st.shots[0] <= p_clock) {
				ev |= 4;
			}
			if (ev != 0) {
				events.push_back(unit);
				events.push_back(static_cast<int64_t>(ev));
			}
		}
		if (baked && i < p_colors.size()) {
			Color data = p_colors[i];
			const float phase = static_cast<float>(clip_time / p_clip.z);
			// Non-turning bones cancel the instance yaw in the shader. Blue
			// selects skinned playback even when phase and yaw are both zero.
			if (data.r != clip_yaw || data.g != phase || data.b != -1.0f) {
				data.r = clip_yaw;
				data.g = phase;
				data.b = -1.0f;
				p_colors[i] = data;
				if (mm) {
					mm->set_instance_custom_data(i, data);
				}
			}
		}
		Transform3D prev = p_drawn[i];
		if (prev != world_xf) {
			p_drawn[i] = world_xf;
			if (mm != nullptr) {
				mm->set_instance_transform(i, world_xf);
			}
		}
	}
	return events;
}

int AnimNative::turret_advance_only(int64_t p_unit, double p_delta, double p_clock, double p_base_turns) {
	int32_t idx = find_turret(p_unit);
	if (idx < 0) {
		return 0;
	}
	return static_cast<int>(advance_turret_entry(turrets_[static_cast<size_t>(idx)], p_delta, p_clock, p_base_turns));
}

Dictionary AnimNative::turret_get_snapshot(int64_t p_unit) const {
	Dictionary d;
	int32_t idx = find_turret(p_unit);
	if (idx < 0) {
		return d;
	}
	const TurretEntry &st = turrets_[static_cast<size_t>(idx)];
	d["name"] = String::utf8(st.name.c_str());
	d["cfg_set"] = st.cfg_set;
	d["yaw"] = st.yaw;
	d["goal"] = st.goal;
	d["seen"] = st.seen;
	d["gun"] = st.gun;
	d["fold"] = st.fold;
	d["target"] = st.target;
	d["target_seen"] = st.target_seen;
	d["next_shot"] = st.next_shot;
	d["since_shot"] = st.since_shot;
	d["launcher"] = st.launcher;
	d["muzzle"] = st.muzzle;
	d["at"] = st.at;
	d["forward"] = st.forward;
	d["heard"] = st.heard;
	d["fired"] = st.fired;
	d["vehicle"] = st.vehicle;
	return d;
}

void AnimNative::turret_set_scalar(int64_t p_unit, int p_field, double p_val) {
	int32_t idx = get_or_create_turret(p_unit);
	TurretEntry &st = turrets_[static_cast<size_t>(idx)];
	switch (p_field) {
		case 0: st.yaw = p_val; break;
		case 1: st.goal = p_val; break;
		case 2: st.seen = (p_val != 0.0); break;
		case 3: st.gun = static_cast<int>(p_val); break;
		case 4: st.fold = p_val; break;
		case 5: st.target_seen = p_val; break;
		case 6: st.next_shot = p_val; break;
		case 7: st.since_shot = p_val; break;
		case 8: st.launcher = static_cast<int>(p_val); break;
		case 9: st.heard = p_val; break;
		case 10: st.fired = static_cast<int>(p_val); break;
		case 11: st.vehicle = (p_val != 0.0); break;
		default: break;
	}
}

void AnimNative::turret_set_vec3(int64_t p_unit, int p_field, const Vector3 &p_val) {
	int32_t idx = get_or_create_turret(p_unit);
	TurretEntry &st = turrets_[static_cast<size_t>(idx)];
	switch (p_field) {
		case 0: st.target = p_val; break;
		case 1: st.muzzle = p_val; break;
		case 2: st.forward = p_val; break;
		case 3: st.at = Vector2(p_val.x, p_val.z); break;
		default: break;
	}
}

PackedFloat64Array AnimNative::turret_get_shots(int64_t p_unit) const {
	PackedFloat64Array out;
	int32_t idx = find_turret(p_unit);
	if (idx < 0) {
		return out;
	}
	const std::vector<double> &shots = turrets_[static_cast<size_t>(idx)].shots;
	out.resize(static_cast<int64_t>(shots.size()));
	double *ptr = out.ptrw();
	for (size_t i = 0; i < shots.size(); i++) {
		ptr[i] = shots[i];
	}
	return out;
}

void AnimNative::turret_set_shots(int64_t p_unit, const PackedFloat64Array &p_shots) {
	int32_t idx = get_or_create_turret(p_unit);
	std::vector<double> &shots = turrets_[static_cast<size_t>(idx)].shots;
	int n = static_cast<int>(p_shots.size());
	shots.resize(static_cast<size_t>(n));
	const double *ptr = p_shots.ptr();
	for (int i = 0; i < n; i++) {
		shots[static_cast<size_t>(i)] = ptr[i];
	}
}

PackedInt64Array AnimNative::turret_all_units() const {
	PackedInt64Array out;
	out.resize(static_cast<int64_t>(turret_map_.size()));
	int64_t *ptr = out.ptrw();
	size_t i = 0;
	for (const auto &kv : turret_map_) {
		ptr[i++] = kv.first;
	}
	return out;
}

// =================================================================================================
// vehicle_anim.gd: tank tracks & spidertron IK
// =================================================================================================

void AnimNative::ensure_track_contour() {
	if (track_contour_ready_) {
		return;
	}
	track_contour_ready_ = true;
	track_segs_.clear();
	track_perim_ = 0.0;

	auto ext_tangent = [](const double a[3], const double b[3], Vector2 &out_a, Vector2 &out_b, double &out_ang) {
		double dy = b[0] - a[0];
		double dz = b[1] - a[1];
		double d = std::sqrt(dy * dy + dz * dz);
		double ratio = gd_clamp((a[2] - b[2]) / d, -1.0, 1.0);
		double ang = std::atan2(dz, dy) + std::acos(ratio);
		double nx = std::cos(ang);
		double nz = std::sin(ang);
		out_a = Vector2(static_cast<real_t>(a[0] + a[2] * nx), static_cast<real_t>(a[1] + a[2] * nz));
		out_b = Vector2(static_cast<real_t>(b[0] + b[2] * nx), static_cast<real_t>(b[1] + b[2] * nz));
		out_ang = ang;
	};

	Vector2 top_a, top_b, diag_a, diag_b, bot_a, bot_b;
	double ang_top = 0.0, ang_diag = 0.0, ang_bot = 0.0;
	ext_tangent(TANK_CIRCLES[0], TANK_CIRCLES[2], top_a, top_b, ang_top);
	ext_tangent(TANK_CIRCLES[2], TANK_CIRCLES[1], diag_a, diag_b, ang_diag);
	ext_tangent(TANK_CIRCLES[1], TANK_CIRCLES[0], bot_a, bot_b, ang_bot);

	double c1_a1 = ang_bot > ang_diag ? (ang_bot - Math_TAU) : ang_bot;
	double c0_a0 = ang_bot < ang_top ? ang_bot : (ang_bot - Math_TAU);

	auto push_line = [&](const Vector2 &p0, const Vector2 &p1, double ang) {
		TrackSeg s;
		s.is_line = true;
		s.p0 = p0;
		s.p1 = p1;
		s.len = static_cast<double>(p0.distance_to(p1));
		s.angle = ang;
		track_segs_.push_back(s);
		track_perim_ += s.len;
	};
	auto push_arc = [&](const double c[3], double a0, double a1) {
		while (a1 > a0) {
			a1 -= Math_TAU;
		}
		TrackSeg s;
		s.is_line = false;
		s.cx = c[0];
		s.cy = c[1];
		s.r = c[2];
		s.a0 = a0;
		s.a1 = a1;
		s.len = c[2] * (a0 - a1);
		track_segs_.push_back(s);
		track_perim_ += s.len;
	};

	push_line(Vector2(static_cast<real_t>(TANK_CLEAT_START_Y), top_b.y), top_b, ang_top);
	push_arc(TANK_CIRCLES[2], ang_top, ang_diag);
	push_line(diag_a, diag_b, ang_diag);
	push_arc(TANK_CIRCLES[1], ang_diag, c1_a1);
	push_line(bot_a, bot_b, ang_bot);
	push_arc(TANK_CIRCLES[0], c0_a0, ang_top - Math_TAU);
	push_line(top_a, Vector2(static_cast<real_t>(TANK_CLEAT_START_Y), top_a.y), ang_top);
}

double AnimNative::track_perimeter() {
	ensure_track_contour();
	return track_perim_;
}

Vector3 AnimNative::sample_track(double s) {
	ensure_track_contour();
	double d = gd_fposmod(s, track_perim_);
	size_t n = track_segs_.size();
	for (size_t i = 0; i < n; i++) {
		const TrackSeg &seg = track_segs_[i];
		if (d <= seg.len || i == n - 1) {
			double t = seg.len <= 1e-8 ? 0.0 : std::min(1.0, d / seg.len);
			if (seg.is_line) {
				Vector2 p = seg.p0.lerp(seg.p1, static_cast<real_t>(t));
				return Vector3(p.x, p.y, static_cast<real_t>(seg.angle));
			}
			double ang = seg.a0 + (seg.a1 - seg.a0) * t;
			return Vector3(
					static_cast<real_t>(seg.cx + seg.r * std::cos(ang)),
					static_cast<real_t>(seg.cy + seg.r * std::sin(ang)),
					static_cast<real_t>(ang));
		}
		d -= seg.len;
	}
	return Vector3(static_cast<real_t>(TANK_CLEAT_START_Y), static_cast<real_t>(TANK_CLEAT_TOP_Z), static_cast<real_t>(Math_PI * 0.5));
}

Vector3 AnimNative::track_sample(double p_s) {
	return sample_track(p_s);
}

Vector3 AnimNative::track_pack_mm(const Ref<MultiMesh> &p_mm, double p_track_x, double p_travel, int p_count) {
	ensure_track_contour();
	if (p_count <= 0) {
		return Vector3();
	}
	// Optional drive for this unique track MultiMesh. Keep distance signed for
	// reverse and steering. Phase is a fraction of one adjacent-cleat pitch.
	static const StringName drive_key("f3d_track_drive");
	if (p_mm.is_valid() && p_mm->has_meta(drive_key)) {
		const Vector2 drive = p_mm->get_meta(drive_key);
		p_travel = p_travel * drive.x + drive.y * track_perim_ / p_count;
	}
	track_buf_.resize(static_cast<int64_t>(p_count) * 12);
	float *ptr = track_buf_.ptrw();
	Vector3 origin0;
	for (int k = 0; k < p_count; k++) {
		Vector3 s = sample_track(track_perim_ * static_cast<double>(k) / static_cast<double>(p_count) + p_travel);
		Transform3D xf(Basis(Vector3(1.0f, 0.0f, 0.0f), static_cast<real_t>(static_cast<double>(s.z) - Math_PI * 0.5)),
				Vector3(static_cast<real_t>(p_track_x), s.y, -s.x));
		if (k == 0) {
			origin0 = xf.origin;
		}
		write_buf_xform(ptr + k * 12, xf);
	}
	if (p_mm.is_valid()) {
		p_mm->set_buffer(track_buf_);
	}
	return origin0;
}

// Opt-in rigid attachments, compiled once by VehicleAnim._pack_part. Rows
// belong to a single rig. Never keep a raw pointer across a pack refresh.
// Each attachment integrates signed turns BEFORE wrapping, so fractional
// fan ratios do not jump whenever the original driver crosses a full turn.
void AnimNative::vehicle_step_parts(const Array &p_parts, double p_delta, double p_fan_turns, const Transform3D &p_chassis) const {
	enum { NODE_ID, PIVOT, INVERSE, AXIS, SLIDE, WAVE, AMOUNT, RATE, PHASE, FAN, FIELDS };
	for (int64_t i = 0; i < p_parts.size(); ++i) {
		Array row = p_parts[i];
		if (row.size() != FIELDS) {
			continue;
		}
		Node3D *node = Object::cast_to<Node3D>(ObjectDB::get_instance(ObjectID(static_cast<int64_t>(row[NODE_ID]))));
		if (!node) {
			continue;
		}
		const double drive = static_cast<bool>(row[FAN]) ? p_fan_turns : 1.0;
		const double phase = gd_fposmod(static_cast<double>(row[PHASE]) +
				p_delta * static_cast<double>(row[RATE]) * drive, 1.0);
		row[PHASE] = phase;
		const int wave = static_cast<int>(row[WAVE]);
		const double sample = wave == 2 ? phase : (wave == 1 ? std::sin(Math_TAU * phase) : 0.5 - 0.5 * std::cos(Math_TAU * phase));
		const real_t amount = static_cast<real_t>(sample * static_cast<double>(row[AMOUNT]));
		const Vector3 slide = row[SLIDE];
		if (slide != Vector3()) {
			node->set_transform(p_chassis * Transform3D(Basis(), slide * amount));
		} else {
			const Transform3D pivot = row[PIVOT];
			const Transform3D inverse = row[INVERSE];
			const Vector3 axis = row[AXIS];
			node->set_transform(p_chassis * pivot * Transform3D(Basis(axis, amount), Vector3()) * inverse);
		}
	}
}

// A vehicle's glTF clips (vehicle_clips.gd row), each a MultiMesh of one. Its custom data is the shader's
// timed instance at rest (anim_baked: flags and speed 0) with the loops gone in g, so the clip stands
// exactly there until the next step. A step of nothing (a parked car, a still clip) uploads nothing.
void AnimNative::vehicle_step_clips(const Array &p_clips, double p_delta, double p_distance, const Transform3D &p_chassis) const {
	enum { NODE_ID, MULTIMESH, RATE, LOOPS, BY_DISTANCE, FIELDS };
	for (int64_t i = 0; i < p_clips.size(); ++i) {
		Array row = p_clips[i];
		if (row.size() != FIELDS) {
			continue;
		}
		Node3D *node = Object::cast_to<Node3D>(ObjectDB::get_instance(ObjectID(static_cast<int64_t>(row[NODE_ID]))));
		if (!node) {
			continue;
		}
		if (node->get_transform() != p_chassis) {
			node->set_transform(p_chassis);
		}
		const double step = static_cast<double>(row[RATE]) * (static_cast<bool>(row[BY_DISTANCE]) ? p_distance : p_delta);
		if (step == 0.0) {
			continue;
		}
		const double loops = gd_fposmod(static_cast<double>(row[LOOPS]) + step, 1.0);
		row[LOOPS] = loops;
		const Ref<MultiMesh> mm = row[MULTIMESH];
		if (mm.is_valid() && mm->get_instance_count() > 0) {
			mm->set_instance_custom_data(0, Color(0.0f, static_cast<float>(loops), -1.0f, 1.0f));
		}
	}
}

Array AnimNative::vehicle_step_chassis(double p_forward_accel, double p_lat_accel, double p_delta,
		double p_stiffness, double p_damping, double p_pitch_gain, double p_roll_gain,
		double p_max_pitch, double p_max_roll, double p_heave, double p_pivot_y,
		double p_pitch, double p_pitch_vel, double p_roll, double p_roll_vel) const {
	double target_pitch = gd_clamp(p_forward_accel * p_pitch_gain, -p_max_pitch, p_max_pitch);
	double target_roll = gd_clamp(-p_lat_accel * p_roll_gain, -p_max_roll, p_max_roll);
	int steps = std::max(1, static_cast<int>(std::ceil(p_delta / 0.015)));
	double dt = p_delta / static_cast<double>(steps);
	double pitch = p_pitch;
	double pitch_vel = p_pitch_vel;
	double roll = p_roll;
	double roll_vel = p_roll_vel;
	for (int i = 0; i < steps; i++) {
		double p_acc = (target_pitch - pitch) * p_stiffness - pitch_vel * p_damping;
		double r_acc = (target_roll - roll) * p_stiffness - roll_vel * p_damping;
		pitch_vel += p_acc * dt;
		roll_vel += r_acc * dt;
		pitch = gd_clamp(pitch + pitch_vel * dt, -p_max_pitch * 1.4, p_max_pitch * 1.4);
		roll = gd_clamp(roll + roll_vel * dt, -p_max_roll * 1.4, p_max_roll * 1.4);
	}
	Vector3 pivot(0.0f, static_cast<real_t>(p_pivot_y), 0.0f);
	Basis rot = Basis(Vector3(1.0f, 0.0f, 0.0f), static_cast<real_t>(pitch))
			* Basis(Vector3(0.0f, 0.0f, 1.0f), static_cast<real_t>(roll));
	Transform3D chassis_xf = Transform3D(Basis(), pivot + Vector3(0.0f, static_cast<real_t>(p_heave), 0.0f))
			* Transform3D(rot, Vector3(0.0f, 0.0f, 0.0f))
			* Transform3D(Basis(), -pivot);
	Array out;
	out.resize(5);
	out[0] = pitch;
	out[1] = pitch_vel;
	out[2] = roll;
	out[3] = roll_vel;
	out[4] = chassis_xf;
	return out;
}

int AnimNative::spider_add_rig(double p_knee_at, double p_step_size, double p_size,
		const PackedVector3Array &p_hip0s, const PackedVector3Array &p_knee0s,
		const PackedVector3Array &p_foot0s, const PackedVector3Array &p_rests,
		const PackedInt32Array &p_groups, const PackedFloat64Array &p_knee_rises,
		const PackedInt64Array &p_upper_ids, const PackedInt64Array &p_lower_ids) {
	int id = -1;
	if (!free_spider_rigs_.empty()) {
		id = free_spider_rigs_.back();
		free_spider_rigs_.pop_back();
		spider_rigs_[static_cast<size_t>(id)] = SpiderRig();
	} else {
		id = static_cast<int>(spider_rigs_.size());
		spider_rigs_.emplace_back();
	}
	SpiderRig &rig = spider_rigs_[static_cast<size_t>(id)];
	rig.used = true;
	rig.knee_at = p_knee_at;
	rig.step_size = p_step_size;
	rig.size = p_size;
	int n = static_cast<int>(p_hip0s.size());
	rig.legs.resize(static_cast<size_t>(n));
	for (int i = 0; i < n; i++) {
		SpiderLeg &l = rig.legs[static_cast<size_t>(i)];
		l.hip0 = p_hip0s[i];
		l.knee0 = p_knee0s[i];
		l.foot0 = p_foot0s[i];
		l.rest = p_rests[i];
		l.group = i < static_cast<int>(p_groups.size()) ? p_groups[i] : 1;
		l.knee_rise = i < static_cast<int>(p_knee_rises.size()) ? p_knee_rises[i] : 1.25;
		l.upper_id = i < static_cast<int>(p_upper_ids.size()) ? static_cast<uint64_t>(p_upper_ids[i]) : 0ULL;
		l.lower_id = i < static_cast<int>(p_lower_ids.size()) ? static_cast<uint64_t>(p_lower_ids[i]) : 0ULL;
	}
	return id;
}

void AnimNative::spider_remove_rig(int p_rig_id) {
	if (p_rig_id < 0 || p_rig_id >= static_cast<int>(spider_rigs_.size())) {
		return;
	}
	if (!spider_rigs_[static_cast<size_t>(p_rig_id)].used) {
		return;
	}
	spider_rigs_[static_cast<size_t>(p_rig_id)] = SpiderRig();
	free_spider_rigs_.push_back(p_rig_id);
}

void AnimNative::spider_clear_rigs() {
	spider_rigs_.clear();
	free_spider_rigs_.clear();
}

PackedVector3Array AnimNative::spider_step_and_ik(int p_rig_id, const Transform3D &p_xf,
		const Vector3 &p_velocity, double p_delta, const PackedVector2Array &p_mod_feet,
		bool p_fresh, double p_bob) {
	PackedVector3Array out_feet;
	if (p_rig_id < 0 || p_rig_id >= static_cast<int>(spider_rigs_.size()) || !spider_rigs_[static_cast<size_t>(p_rig_id)].used) {
		return out_feet;
	}
	SpiderRig &rig = spider_rigs_[static_cast<size_t>(p_rig_id)];
	int n = static_cast<int>(rig.legs.size());
	if (n == 0) {
		return out_feet;
	}

	auto ground_v = [](const Vector3 &p) -> Vector3 {
		return Vector3(p.x, 0.0f, p.z);
	};
	auto step_to = [&](SpiderLeg &leg, const Vector3 &to_in) {
		Vector3 to = ground_v(to_in);
		if (leg.step < 0.0) {
			leg.from = leg.foot;
			leg.from.y = 0.0f;
			leg.step = 0.0;
		}
		leg.to = to;
	};

	if (!rig.placed) {
		for (SpiderLeg &leg : rig.legs) {
			leg.foot = ground_v(p_xf.xform(leg.rest));
			leg.from = leg.foot;
			leg.to = leg.foot;
		}
		rig.placed = true;
	}

	if (p_fresh && static_cast<int>(p_mod_feet.size()) >= n) {
		const Vector2 *fp = p_mod_feet.ptr();
		for (int i = 0; i < n; i++) {
			Vector3 at(fp[i].x, 0.0f, fp[i].y);
			if (at.distance_to(rig.legs[static_cast<size_t>(i)].to) > 0.05f) {
				step_to(rig.legs[static_cast<size_t>(i)], at);
			}
		}
	} else {
		bool mid_step = false;
		for (const SpiderLeg &leg : rig.legs) {
			if (leg.step >= 0.0 && leg.group == rig.stepping_group) {
				mid_step = true;
				break;
			}
		}
		if (!mid_step) {
			bool moving = Vector2(p_velocity.x, p_velocity.z).length() > 0.1f;
			Vector3 lead = p_velocity * static_cast<real_t>(SPIDER_STEP_LEAD);
			lead.y = 0.0f;
			double trigger = moving ? rig.step_size : rig.step_size * SPIDER_STEP_TIDY;
			double worst = 0.0;
			int group = 0;
			for (const SpiderLeg &leg : rig.legs) {
				Vector3 want = p_xf.xform(leg.rest) + lead;
				double d = static_cast<double>(Vector2(want.x - leg.to.x, want.z - leg.to.z).length());
				if (d > trigger && d > worst && leg.group != rig.stepping_group) {
					worst = d;
					group = leg.group;
				}
			}
			if (group == 0) {
				for (const SpiderLeg &leg : rig.legs) {
					Vector3 want = p_xf.xform(leg.rest) + lead;
					if (static_cast<double>(Vector2(want.x - leg.to.x, want.z - leg.to.z).length()) > trigger * 1.5) {
						group = leg.group;
						break;
					}
				}
			}
			if (group != 0) {
				rig.stepping_group = group;
				for (SpiderLeg &leg : rig.legs) {
					if (leg.group == group) {
						step_to(leg, p_xf.xform(leg.rest) + lead);
					}
				}
			}
		}
	}

	Transform3D xf_inv = p_xf.affine_inverse();
	Vector3 hip_lift(0.0f, static_cast<real_t>(p_bob), 0.0f);
	double sqrt_size = std::sqrt(rig.size);
	out_feet.resize(n);
	Vector3 *feet_ptr = out_feet.ptrw();

	for (int i = 0; i < n; i++) {
		SpiderLeg &leg = rig.legs[static_cast<size_t>(i)];
		if (leg.step >= 0.0) {
			double span = std::max(static_cast<double>(leg.from.distance_to(leg.to)), 0.01);
			double time = std::max(span / (SPIDER_STEP_SPEED * sqrt_size), SPIDER_STEP_MIN_TIME);
			leg.step = std::min(leg.step + p_delta / time, 1.0);
			leg.foot = leg.from.lerp(leg.to, static_cast<real_t>(leg.step));
			leg.foot.y = static_cast<real_t>(SPIDER_STEP_LIFT * rig.size * std::min(span / (1.5 * rig.size), 1.0) * std::sin(leg.step * Math_PI));
			if (leg.step >= 1.0) {
				leg.step = -1.0;
				leg.foot = leg.to;
			}
		}
		feet_ptr[i] = leg.foot;
		Vector3 hip = leg.hip0 + hip_lift;
		Vector3 foot_local = xf_inv.xform(leg.foot);
		Vector3 knee = hip.lerp(foot_local, static_cast<real_t>(rig.knee_at));
		knee.y = std::max(hip.y, foot_local.y) + static_cast<real_t>(leg.knee_rise);
		if (leg.upper_id != 0ULL) {
			Node3D *up = Object::cast_to<Node3D>(ObjectDB::get_instance(ObjectID(leg.upper_id)));
			if (up != nullptr) {
				up->set_transform(spider_segment_xf(leg.hip0, leg.knee0, hip, knee));
			}
		}
		if (leg.lower_id != 0ULL) {
			Node3D *lo = Object::cast_to<Node3D>(ObjectDB::get_instance(ObjectID(leg.lower_id)));
			if (lo != nullptr) {
				lo->set_transform(spider_segment_xf(leg.knee0, leg.foot0, knee, foot_local));
			}
		}
	}
	return out_feet;
}

Transform3D AnimNative::spider_segment(const Vector3 &p_a0, const Vector3 &p_b0,
		const Vector3 &p_a1, const Vector3 &p_b1) const {
	return spider_segment_xf(p_a0, p_b0, p_a1, p_b1);
}

// =================================================================================================
// ClassDB bindings
// =================================================================================================

void AnimNative::_bind_methods() {
	// anim.gd
	ClassDB::bind_method(D_METHOD("anim_reset"), &AnimNative::anim_reset);
	ClassDB::bind_method(D_METHOD("anim_state_count"), &AnimNative::anim_state_count);
	ClassDB::bind_method(D_METHOD("anim_ensure_key", "key"), &AnimNative::anim_ensure_key);
	ClassDB::bind_method(D_METHOD("anim_set_wound", "unit", "packed"), &AnimNative::anim_set_wound);
	ClassDB::bind_method(D_METHOD("anim_set_speed", "unit", "sixteenths"), &AnimNative::anim_set_speed);
	ClassDB::bind_method(D_METHOD("anim_worm_states", "states"), &AnimNative::anim_worm_states);
	ClassDB::bind_method(D_METHOD("anim_clear_wounds"), &AnimNative::anim_clear_wounds);
	ClassDB::bind_method(D_METHOD("anim_dist_at", "key", "time"), &AnimNative::anim_dist_at);
	ClassDB::bind_method(D_METHOD("anim_get_linear", "key", "part_kind", "time", "rate", "phase", "apply", "open"), &AnimNative::anim_get_linear);
	ClassDB::bind_method(D_METHOD("anim_set_linear", "key", "part_kind", "at", "amount", "open"), &AnimNative::anim_set_linear);
	ClassDB::bind_method(D_METHOD("anim_set_strike", "key", "time"), &AnimNative::anim_set_strike);
	ClassDB::bind_method(D_METHOD("glow_lay", "canvas", "width", "height", "picture", "picture_width", "picture_height", "x", "y"), &AnimNative::glow_lay);
	ClassDB::bind_method(D_METHOD("glow_machine_changes", "units", "at", "ranges", "was", "entities", "working", "temps", "focus", "radius", "guess"), &AnimNative::glow_machine_changes);
	ClassDB::bind_method(D_METHOD("glow_ore_buffer", "ores", "counts", "covers", "chunk_x", "chunk_y", "variations"), &AnimNative::glow_ore_buffer);
	ClassDB::bind_method(D_METHOD("anim_screen_span", "points"), &AnimNative::anim_screen_span);
	ClassDB::bind_method(D_METHOD("anim_heat_levels", "temps", "kinds", "before", "whole"), &AnimNative::anim_heat_levels);
	ClassDB::bind_method(D_METHOD("anim_place_group", "kind", "keys", "units", "stateful", "hint_sg", "bases",
			"customs", "working", "arm_working", "heat_working", "world_entities", "gd_wounds",
			"has_part", "part_kind", "part_rate", "part_phase", "always", "roller", "scatter",
			"upright", "is_silo_door", "lit_mask", "woundable", "time", "epoch", "mm",
			"buf", "stride", "custom_off"), &AnimNative::anim_place_group);
	ClassDB::bind_method(D_METHOD("anim_write_indices", "indices", "kind", "keys", "units", "stateful",
			"hint_sg", "customs", "working", "arm_working", "heat_working", "world_entities", "gd_wounds",
			"has_part", "part_kind", "part_rate", "part_phase", "always", "roller", "scatter",
			"is_silo_door", "lit_mask", "woundable", "time", "epoch", "mm",
			"buf", "stride", "custom_off"), &AnimNative::anim_write_indices);
	ClassDB::bind_method(D_METHOD("anim_step_worms", "keys", "units", "bases", "drawn", "customs", "mm",
			"focus", "range1", "range2", "worm_override", "delta", "attacks_reported",
			"attack_targets", "gd_wounds"), &AnimNative::anim_step_worms);
	ClassDB::bind_method(D_METHOD("anim_step_gates", "keys", "units", "bases", "stateful", "customs", "mm",
			"working", "part_kind", "part_rate", "part_phase", "time", "epoch", "me", "gate_guess",
			"do_look", "near_flags", "woundable", "gd_wounds"), &AnimNative::anim_step_gates);
	ClassDB::bind_method(D_METHOD("anim_step_roboports", "keys", "units", "stateful", "customs", "mm",
			"working", "part_kind", "part_rate", "part_phase", "time", "epoch", "look_threshold",
			"near_flags", "looked_now", "woundable", "gd_wounds"), &AnimNative::anim_step_roboports);
	ClassDB::bind_method(D_METHOD("anim_step_hatches", "keys", "units", "stateful", "customs", "mm",
			"working", "part_kind", "part_rate", "part_phase", "time", "epoch", "open_flags",
			"woundable", "gd_wounds"), &AnimNative::anim_step_hatches);
	ClassDB::bind_method(D_METHOD("anim_sweep_some", "entities", "state_keys", "states", "wounds",
			"wound_groups", "sweep_at", "sweep_stage", "sweep_wounds", "sweep_wound_groups", "usec"), &AnimNative::anim_sweep_some);
	ClassDB::bind_method(D_METHOD("anim_cleanup_all", "entities", "state_keys", "states", "wounds", "wound_groups"), &AnimNative::anim_cleanup_all);
	ClassDB::bind_method(D_METHOD("anim_tick_clear_chunks"), &AnimNative::anim_tick_clear_chunks);
	ClassDB::bind_method(D_METHOD("anim_tick_erase_chunk", "cx", "cy"), &AnimNative::anim_tick_erase_chunk);
	ClassDB::bind_method(D_METHOD("anim_tick_set_chunk", "cx", "cy", "groups"), &AnimNative::anim_tick_set_chunk);
	ClassDB::bind_method(D_METHOD("anim_tick_set_group_look", "cx", "cy", "slot", "look"), &AnimNative::anim_tick_set_group_look);
	ClassDB::bind_method(D_METHOD("anim_tick_chunk_count"), &AnimNative::anim_tick_chunk_count);
	ClassDB::bind_method(D_METHOD("anim_tick_select_registered", "focus", "radius", "turret_radius", "delta",
			"check_behind", "bc_hidden", "bc_to_hide", "bc_to_show"), &AnimNative::anim_tick_select_registered);
	ClassDB::bind_method(D_METHOD("anim_tick_scan_grid", "world_chunks", "focus", "radius", "turret_radius",
			"use_tick_groups", "check_behind", "bc_hidden", "bc_to_hide", "bc_to_show"), &AnimNative::anim_tick_scan_grid);

	// turrets.gd
	ClassDB::bind_method(D_METHOD("turret_clear"), &AnimNative::turret_clear);
	ClassDB::bind_method(D_METHOD("turret_forget", "unit"), &AnimNative::turret_forget);
	ClassDB::bind_method(D_METHOD("turret_count"), &AnimNative::turret_count);
	ClassDB::bind_method(D_METHOD("turret_has", "unit"), &AnimNative::turret_has);
	ClassDB::bind_method(D_METHOD("turret_register_cfg", "name", "rot", "prep", "fold", "cooldown",
			"omni", "relative", "vehicle", "torso", "is_artillery", "drop", "back", "squeeze",
			"pitch", "recoil_dist", "recoil_time"), &AnimNative::turret_register_cfg);
	ClassDB::bind_method(D_METHOD("turret_set_proto", "unit", "name", "vehicle"), &AnimNative::turret_set_proto);
	ClassDB::bind_method(D_METHOD("turret_handle_states", "list", "clock", "ammo_fire_guard",
			"target_hold", "fold_delay", "report_seconds", "max_queued"), &AnimNative::turret_handle_states);
	ClassDB::bind_method(D_METHOD("turret_handle_fire", "unit", "target", "clock"), &AnimNative::turret_handle_fire);
	ClassDB::bind_method(D_METHOD("turret_pose", "yaw", "fold", "pivot", "pivot_inv", "size",
			"head_front_left", "drop", "back", "squeeze", "pitch", "recoil_dist", "recoil_time",
			"since_shot"), &AnimNative::turret_pose);
	ClassDB::bind_method(D_METHOD("turret_step_one", "unit", "model", "base", "pivot", "pivot_inv",
			"size", "head_front_left", "muzzle_local", "delta", "clock"), &AnimNative::turret_step_one);
	ClassDB::bind_method(D_METHOD("turrets_step_group", "units", "bases", "drawn", "mm", "model",
			"pivot", "pivot_inv", "size", "head_front_left", "muzzle_local", "delta", "clock", "clip", "colors"), &AnimNative::turrets_step_group, DEFVAL(Vector3()), DEFVAL(Array()));
	ClassDB::bind_method(D_METHOD("turret_advance_only", "unit", "delta", "clock", "base_turns"), &AnimNative::turret_advance_only);
	ClassDB::bind_method(D_METHOD("turret_get_snapshot", "unit"), &AnimNative::turret_get_snapshot);
	ClassDB::bind_method(D_METHOD("turret_set_scalar", "unit", "field", "val"), &AnimNative::turret_set_scalar);
	ClassDB::bind_method(D_METHOD("turret_set_vec3", "unit", "field", "val"), &AnimNative::turret_set_vec3);
	ClassDB::bind_method(D_METHOD("turret_get_shots", "unit"), &AnimNative::turret_get_shots);
	ClassDB::bind_method(D_METHOD("turret_set_shots", "unit", "shots"), &AnimNative::turret_set_shots);
	ClassDB::bind_method(D_METHOD("turret_all_units"), &AnimNative::turret_all_units);

	// vehicle_anim.gd
	ClassDB::bind_method(D_METHOD("track_perimeter"), &AnimNative::track_perimeter);
	ClassDB::bind_method(D_METHOD("track_sample", "s"), &AnimNative::track_sample);
	ClassDB::bind_method(D_METHOD("track_pack_mm", "mm", "track_x", "travel", "count"), &AnimNative::track_pack_mm);
	ClassDB::bind_method(D_METHOD("vehicle_step_parts", "parts", "delta", "fan_turns", "chassis"), &AnimNative::vehicle_step_parts);
	ClassDB::bind_method(D_METHOD("vehicle_step_clips", "clips", "delta", "distance", "chassis"), &AnimNative::vehicle_step_clips);
	ClassDB::bind_method(D_METHOD("vehicle_step_chassis", "forward_accel", "lat_accel", "delta",
			"stiffness", "damping", "pitch_gain", "roll_gain", "max_pitch", "max_roll",
			"heave", "pivot_y", "pitch", "pitch_vel", "roll", "roll_vel"), &AnimNative::vehicle_step_chassis);
	ClassDB::bind_method(D_METHOD("spider_add_rig", "knee_at", "step_size", "size", "hip0s", "knee0s",
			"foot0s", "rests", "groups", "knee_rises", "upper_ids", "lower_ids"), &AnimNative::spider_add_rig);
	ClassDB::bind_method(D_METHOD("spider_remove_rig", "rig_id"), &AnimNative::spider_remove_rig);
	ClassDB::bind_method(D_METHOD("spider_clear_rigs"), &AnimNative::spider_clear_rigs);
	ClassDB::bind_method(D_METHOD("spider_step_and_ik", "rig_id", "xf", "velocity", "delta",
			"mod_feet", "fresh", "bob"), &AnimNative::spider_step_and_ik);
	ClassDB::bind_method(D_METHOD("spider_segment", "a0", "b0", "a1", "b1"), &AnimNative::spider_segment);
}
