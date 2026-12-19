#include "biter_anim_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/transform3d.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <unordered_set>

using namespace godot;

namespace {

constexpr float PI_F = 3.14159265358979323846f;
constexpr float TAU_F = 6.28318530717958647692f;
constexpr float MAX_ACTIVE_DIST = 52.0f;
constexpr float OVERRIDE_TTL = 0.16f;
constexpr float FLINCH_DURATION = 0.18f;
constexpr float STALE_UNIT_TIME = 2.0f;

inline float clampf_(float v, float lo, float hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline float lerpf_(float a, float b, float t) {
	return a + (b - a) * t;
}

inline float wrap_pi_(float angle) {
	float r = std::fmod(angle + PI_F, TAU_F);
	if (r < 0.0f) {
		r += TAU_F;
	}
	return r - PI_F;
}

struct TierTableEntry {
	const char *name;
	float gait;
	float bite;
	float flinch;
};

constexpr TierTableEntry TIER_TABLE[] = {
	{ "small-biter", 1.25f, 1.25f, 1.25f },
	{ "medium-biter", 1.05f, 1.15f, 1.00f },
	{ "big-biter", 0.90f, 1.08f, 0.75f },
	{ "behemoth-biter", 0.80f, 1.05f, 0.55f },
	{ "small-spitter", 1.30f, 1.20f, 1.35f },
	{ "medium-spitter", 1.12f, 1.15f, 1.10f },
	{ "big-spitter", 0.96f, 1.10f, 0.85f },
	{ "behemoth-spitter", 0.86f, 1.05f, 0.65f },
	{ "small-wriggler-pentapod", 1.30f, 1.25f, 1.35f },
	{ "medium-wriggler-pentapod", 1.10f, 1.15f, 1.10f },
	{ "big-wriggler-pentapod", 0.92f, 1.08f, 0.85f },
	{ "small-wriggler-pentapod-premature", 1.30f, 1.25f, 1.35f },
	{ "medium-wriggler-pentapod-premature", 1.10f, 1.15f, 1.10f },
	{ "big-wriggler-pentapod-premature", 0.92f, 1.08f, 0.85f },
};

const TierTableEntry *find_tier(const String &p_proto) {
	const CharString cs = p_proto.utf8();
	const char *s = cs.get_data();
	if (s == nullptr) {
		return nullptr;
	}
	for (const TierTableEntry &e : TIER_TABLE) {
		if (std::strcmp(s, e.name) == 0) {
			return &e;
		}
	}
	return nullptr;
}

} // namespace

BiterAnimNative::BiterAnimNative() :
		sn_name("name"),
		sn_unit("unit"),
		sn_pos("pos"),
		sn_yaw("yaw"),
		sn_speed("speed"),
		sn_attacking("attacking") {
}

void BiterAnimNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("clear"), &BiterAnimNative::clear);
	ClassDB::bind_method(D_METHOD("set_seed", "seed"), &BiterAnimNative::set_seed);
	ClassDB::bind_method(D_METHOD("on_died", "unit"), &BiterAnimNative::on_died);
	ClassDB::bind_method(D_METHOD("unit_count"), &BiterAnimNative::unit_count);
	ClassDB::bind_method(D_METHOD("has_unit", "unit"), &BiterAnimNative::has_unit);
	ClassDB::bind_method(D_METHOD("is_supported", "proto"), &BiterAnimNative::is_supported);
	ClassDB::bind_method(D_METHOD("tier_gait", "proto"), &BiterAnimNative::tier_gait);
	ClassDB::bind_method(D_METHOD("tier_bite", "proto"), &BiterAnimNative::tier_bite);
	ClassDB::bind_method(D_METHOD("tier_flinch_scale", "proto"), &BiterAnimNative::tier_flinch_scale);
	ClassDB::bind_method(D_METHOD("on_damaged", "unit", "proto", "pos", "has_cause", "cause_pos",
								 "damage_type", "dmg", "src", "rand_angle"),
			&BiterAnimNative::on_damaged, DEFVAL(-1.0));
	ClassDB::bind_method(D_METHOD("step_batch", "step_dt", "focus", "units", "protos", "positions",
								 "yaws", "speeds", "attacking"),
			&BiterAnimNative::step_batch);
	ClassDB::bind_method(D_METHOD("step_entries", "step_dt", "focus", "entries"), &BiterAnimNative::step_entries);
	ClassDB::bind_method(D_METHOD("last_units"), &BiterAnimNative::last_units);
	ClassDB::bind_method(D_METHOD("last_overrides"), &BiterAnimNative::last_overrides);
	ClassDB::bind_method(D_METHOD("last_xforms"), &BiterAnimNative::last_xforms);
	ClassDB::bind_method(D_METHOD("last_seen_protos"), &BiterAnimNative::last_seen_protos);
}

float BiterAnimNative::randf() {
	uint64_t x = rng_state;
	x ^= x >> 12;
	x ^= x << 25;
	x ^= x >> 27;
	rng_state = x;
	return (float)((x * 0x2545F4914F6CDD1DULL) >> 40) * (1.0f / 16777216.0f);
}

void BiterAnimNative::clear() {
	units.clear();
	clock = 0.0f;
	out_units.clear();
	out_overrides.clear();
	out_xforms.clear();
	out_seen_protos.clear();
}

void BiterAnimNative::set_seed(int64_t p_seed) {
	rng_state = (uint64_t)p_seed;
	if (rng_state == 0) {
		rng_state = 0x9E3779B97F4A7C15ULL;
	}
}

void BiterAnimNative::on_died(int64_t p_unit) {
	if (p_unit != 0) {
		units.erase(p_unit);
	}
}

bool BiterAnimNative::is_supported(const String &p_proto) const {
	return p_proto.ends_with("-biter") || p_proto.ends_with("-spitter") || p_proto.contains("-wriggler-pentapod");
}

double BiterAnimNative::tier_gait(const String &p_proto) const {
	const TierTableEntry *e = find_tier(p_proto);
	return e != nullptr ? (double)e->gait : 1.0;
}

double BiterAnimNative::tier_bite(const String &p_proto) const {
	const TierTableEntry *e = find_tier(p_proto);
	return e != nullptr ? (double)e->bite : 1.1;
}

double BiterAnimNative::tier_flinch_scale(const String &p_proto) const {
	const TierTableEntry *e = find_tier(p_proto);
	return e != nullptr ? (double)e->flinch : 1.0;
}

bool BiterAnimNative::on_damaged(int64_t p_unit, const String &p_proto, const Vector3 &p_pos, bool p_has_cause,
		const Vector3 &p_cause_pos, const String &p_damage_type, int p_dmg, const String &p_src,
		double p_rand_angle) {
	if (p_unit == 0 || !is_supported(p_proto)) {
		return false;
	}
	Vector3 dir(0.0f, 0.0f, 0.0f);
	if (p_has_cause) {
		dir = p_pos - p_cause_pos;
		dir.y = 0.0f;
	}
	if (dir.length_squared() > 0.0004f) {
		dir = dir.normalized();
	} else {
		const float a = p_rand_angle >= 0.0 ? (float)p_rand_angle : (randf() * TAU_F);
		dir = Vector3(std::cos(a), 0.0f, std::sin(a));
	}

	float strength = (float)tier_flinch_scale(p_proto);
	const String dt_low = p_damage_type.to_lower();
	const String src_low = p_src.to_lower();
	if (dt_low == "explosion" || dt_low == "impact") {
		strength *= 1.35f;
	} else if (dt_low == "fire" || dt_low == "poison" || dt_low == "acid") {
		strength *= 0.6f;
	} else if (p_dmg >= 450 || src_low.contains("shotgun")) {
		strength *= 1.25f;
	} else if (p_dmg > 0 && p_dmg < 80) {
		strength *= 0.75f;
	}

	UnitState &st = units[p_unit];
	st.flinch_t = FLINCH_DURATION;
	st.flinch_dir = dir;
	st.flinch_str = strength;
	st.last_seen = clock;
	return true;
}

void BiterAnimNative::prune_stale() {
	for (auto it = units.begin(); it != units.end();) {
		if (clock - it->second.last_seen > STALE_UNIT_TIME && it->second.flinch_t <= 0.0f) {
			it = units.erase(it);
		} else {
			++it;
		}
	}
}

int BiterAnimNative::step_one(int64_t p_unit, const String &p_proto, const Vector3 &p_pos, float p_yaw, float p_speed,
		bool p_attacking, float p_step_dt, const Vector2 &p_focus, float p_max_d2) {
	if (p_unit == 0 || !is_supported(p_proto)) {
		return 0;
	}
	const float dx = p_pos.x - p_focus.x;
	const float dz = p_pos.z - p_focus.y;
	auto it = units.find(p_unit);
	const bool st_exists = (it != units.end());
	float flinch_t = st_exists ? it->second.flinch_t : 0.0f;
	if (dx * dx + dz * dz > p_max_d2 && flinch_t <= 0.0f) {
		return 0;
	}

	const bool moving = p_speed > 0.15f;
	if (!moving && !p_attacking && flinch_t <= 0.0f) {
		if (st_exists) {
			UnitState &st_idle = it->second;
			st_idle.prev_yaw = p_yaw;
			st_idle.prev_speed = p_speed;
			const float damp = std::min(p_step_dt * 10.0f, 1.0f);
			st_idle.roll = lerpf_(st_idle.roll, 0.0f, damp);
			st_idle.pitch = lerpf_(st_idle.pitch, 0.0f, damp);
			st_idle.last_seen = clock;
		}
		return 0;
	}

	UnitState &st = st_exists ? it->second : units[p_unit];
	if (!st.init) {
		st.prev_yaw = p_yaw;
		st.prev_speed = p_speed;
		st.init = true;
	}

	const float dt_safe = std::max(p_step_dt, 0.001f);
	const float dyaw = wrap_pi_(p_yaw - st.prev_yaw);
	const float yaw_rate = dyaw / dt_safe;
	const float accel = (p_speed - st.prev_speed) / dt_safe;

	const float target_roll = clampf_(-yaw_rate * 0.055f * clampf_(p_speed * 0.3f, 0.2f, 1.2f), -0.32f, 0.32f);
	float target_pitch = clampf_(-accel * 0.018f, -0.14f, 0.16f);
	if (p_attacking) {
		target_pitch -= 0.08f;
	} else if (moving) {
		target_pitch += clampf_(-p_speed * 0.012f, -0.10f, 0.0f);
	}

	const float blend = std::min(p_step_dt * 12.0f, 1.0f);
	const float roll = lerpf_(st.roll, target_roll, blend);
	const float pitch = lerpf_(st.pitch, target_pitch, blend);

	Vector3 offset(0.0f, 0.0f, 0.0f);
	float flinch_pitch = 0.0f;
	float flinch_roll = 0.0f;
	float flinch_yaw = 0.0f;

	flinch_t = st.flinch_t;
	if (flinch_t > 0.0f) {
		const float frac = clampf_(flinch_t / FLINCH_DURATION, 0.0f, 1.0f);
		const float env = std::sin(frac * PI_F);
		const Vector3 &f_dir = st.flinch_dir;
		const float f_str = st.flinch_str;
		const float sy = std::sin(p_yaw);
		const float cy = std::cos(p_yaw);
		const Vector3 fwd(-sy, 0.0f, -cy);
		const Vector3 right(cy, 0.0f, -sy);
		const float fwd_dot = f_dir.dot(fwd);
		const float right_dot = f_dir.dot(right);
		offset = f_dir * (0.14f * env * f_str) + Vector3(0.0f, 0.06f * env * f_str, 0.0f);
		flinch_pitch = -fwd_dot * 0.28f * env * f_str;
		flinch_roll = -right_dot * 0.34f * env * f_str;
		flinch_yaw = right_dot * 0.14f * env * f_str;
		st.flinch_t = std::max(0.0f, flinch_t - p_step_dt);
	}

	st.prev_yaw = p_yaw;
	st.prev_speed = p_speed;
	st.roll = roll;
	st.pitch = pitch;
	st.last_seen = clock;

	const float out_p = pitch + flinch_pitch;
	const float out_r = roll + flinch_roll;
	const float out_y = flinch_yaw;
	const float gait_mul = (float)tier_gait(p_proto);
	const float bite_mul = p_attacking ? (float)tier_bite(p_proto) : 1.0f;

	scratch_units.push_back(p_unit);

	scratch_overrides.push_back(out_p);
	scratch_overrides.push_back(out_r);
	scratch_overrides.push_back(out_y);
	scratch_overrides.push_back(offset.x);
	scratch_overrides.push_back(offset.y);
	scratch_overrides.push_back(offset.z);
	scratch_overrides.push_back(gait_mul);
	scratch_overrides.push_back(bite_mul);
	scratch_overrides.push_back(OVERRIDE_TTL);

	const Basis b = Basis::from_euler(Vector3(out_p, p_yaw + out_y, out_r));
	const Vector3 origin = p_pos + offset;
	scratch_xforms.push_back(b.rows[0][0]);
	scratch_xforms.push_back(b.rows[0][1]);
	scratch_xforms.push_back(b.rows[0][2]);
	scratch_xforms.push_back(origin.x);
	scratch_xforms.push_back(b.rows[1][0]);
	scratch_xforms.push_back(b.rows[1][1]);
	scratch_xforms.push_back(b.rows[1][2]);
	scratch_xforms.push_back(origin.y);
	scratch_xforms.push_back(b.rows[2][0]);
	scratch_xforms.push_back(b.rows[2][1]);
	scratch_xforms.push_back(b.rows[2][2]);
	scratch_xforms.push_back(origin.z);

	return 1;
}

void BiterAnimNative::commit_scratch() {
	const int64_t nu = (int64_t)scratch_units.size();
	out_units.resize(nu);
	if (nu > 0) {
		std::memcpy(out_units.ptrw(), scratch_units.data(), (size_t)nu * sizeof(int64_t));
	}
	const int64_t no = (int64_t)scratch_overrides.size();
	out_overrides.resize(no);
	if (no > 0) {
		std::memcpy(out_overrides.ptrw(), scratch_overrides.data(), (size_t)no * sizeof(float));
	}
	const int64_t nx = (int64_t)scratch_xforms.size();
	out_xforms.resize(nx);
	if (nx > 0) {
		std::memcpy(out_xforms.ptrw(), scratch_xforms.data(), (size_t)nx * sizeof(float));
	}
}

int BiterAnimNative::step_batch(double p_step_dt, const Vector2 &p_focus, const PackedInt64Array &p_units,
		const PackedStringArray &p_protos, const PackedVector3Array &p_positions,
		const PackedFloat32Array &p_yaws, const PackedFloat32Array &p_speeds,
		const PackedByteArray &p_attacking) {
	out_units.clear();
	out_overrides.clear();
	out_xforms.clear();
	out_seen_protos.clear();
	scratch_units.clear();
	scratch_overrides.clear();
	scratch_xforms.clear();
	if (p_step_dt <= 0.0) {
		return 0;
	}
	const float step_dt = (float)p_step_dt;
	clock += step_dt;

	const int n = std::min({ (int)p_units.size(), (int)p_protos.size(), (int)p_positions.size(),
			(int)p_yaws.size(), (int)p_speeds.size(), (int)p_attacking.size() });
	if (n <= 0) {
		if (!units.empty()) {
			prune_stale();
		}
		return 0;
	}

	scratch_units.reserve((size_t)n);
	scratch_overrides.reserve((size_t)n * OVERRIDE_STRIDE);
	scratch_xforms.reserve((size_t)n * XFORM_STRIDE);

	const int64_t *u_ptr = p_units.ptr();
	const Vector3 *pos_ptr = p_positions.ptr();
	const float *yaw_ptr = p_yaws.ptr();
	const float *spd_ptr = p_speeds.ptr();
	const uint8_t *atk_ptr = p_attacking.ptr();

	const float max_d2 = MAX_ACTIVE_DIST * MAX_ACTIVE_DIST;
	int emitted = 0;
	for (int i = 0; i < n; i++) {
		const String &proto = p_protos[i];
		if (is_supported(proto) && !out_seen_protos.has(proto)) {
			out_seen_protos.push_back(proto);
		}
		emitted += step_one(u_ptr[i], proto, pos_ptr[i], yaw_ptr[i], spd_ptr[i], atk_ptr[i] != 0,
				step_dt, p_focus, max_d2);
	}
	commit_scratch();
	prune_stale();
	return emitted;
}

int BiterAnimNative::step_entries(double p_step_dt, const Vector2 &p_focus, const Array &p_entries) {
	out_units.clear();
	out_overrides.clear();
	out_xforms.clear();
	out_seen_protos.clear();
	scratch_units.clear();
	scratch_overrides.clear();
	scratch_xforms.clear();
	if (p_step_dt <= 0.0) {
		return 0;
	}
	const float step_dt = (float)p_step_dt;
	clock += step_dt;

	const int n = (int)p_entries.size();
	if (n <= 0) {
		if (!units.empty()) {
			prune_stale();
		}
		return 0;
	}

	scratch_units.reserve((size_t)n);
	scratch_overrides.reserve((size_t)n * OVERRIDE_STRIDE);
	scratch_xforms.reserve((size_t)n * XFORM_STRIDE);

	const float max_d2 = MAX_ACTIVE_DIST * MAX_ACTIVE_DIST;
	int emitted = 0;
	for (int i = 0; i < n; i++) {
		const Variant &item = p_entries[i];
		if (item.get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary entry = item;
		const String proto = entry.get(sn_name, "");
		if (!is_supported(proto)) {
			continue;
		}
		if (!out_seen_protos.has(proto)) {
			out_seen_protos.push_back(proto);
		}
		const int64_t unit = (int64_t)entry.get(sn_unit, 0);
		if (unit == 0) {
			continue;
		}
		const Variant pos_v = entry.get(sn_pos, Vector3());
		const Vector3 pos = pos_v.get_type() == Variant::VECTOR3 ? (Vector3)pos_v : Vector3();
		const float yaw = (float)(double)entry.get(sn_yaw, 0.0);
		const float speed = (float)(double)entry.get(sn_speed, 0.0);
		const bool attacking = (bool)entry.get(sn_attacking, false);
		emitted += step_one(unit, proto, pos, yaw, speed, attacking, step_dt, p_focus, max_d2);
	}
	commit_scratch();
	prune_stale();
	return emitted;
}
