// SPDX-License-Identifier: GPL-3.0-or-later
#include "character_rig_native.h"

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/plane.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <string>

using namespace godot;

namespace {

static constexpr double kPi = 3.14159265358979323846;
static constexpr double kTau = kPi * 2.0;
static constexpr double kDegToRad = kPi / 180.0;
static constexpr double kRadToDeg = 180.0 / kPi;

// CharacterAnim constants
static constexpr double kIdleLoop = 22.0 / (0.15 * 60.0);
static constexpr double kRunLoop = 22.0 * 0.13 / 0.6;
static constexpr double kMechRunLoop = 22.0 * 0.13 / 0.37;
static constexpr double kMineLoop = 26.0 / (0.9 * 60.0);
static constexpr double kMineStrike = 19.0 / 26.0;
static constexpr double kMechMineLoop = 27.0 / (0.45 * 60.0);
static constexpr double kCombatSeconds = 10.0;
static constexpr double kFallSeconds = 0.7;
static constexpr double kBlendRate = 9.0;
static constexpr double kMaxTwist = 1.25;
static constexpr double kRunSpeed = 0.15 * 60.0;
static constexpr double kCadenceMax = 2.0;
static constexpr double kCadenceMin = 0.55;
static constexpr double kDutyMin = 0.07;
static constexpr double kDutyMax = 0.42;
static constexpr double kSettleSeconds = 0.45;
static constexpr double kTakeOff = 16.0 / (0.6 * 60.0);
static constexpr double kLanding = 16.0 / (0.6 * 60.0);
static constexpr double kAirShake = 5.0 / (0.2 * 60.0);
static constexpr double kHoverBob = 1.8;
static constexpr double kLandFrom = 0.55;

// Avatar constants
static constexpr double kFollowRate = 18.0;
static constexpr double kSideRate = 3.0;
static constexpr double kMaxOff = 0.2;
static constexpr double kAngleHold = 10.0;
static constexpr double kStepUpRate = 30.0;
static constexpr double kStepDownRate = 20.0;
static constexpr double kLiftMax = 16.0;
static constexpr double kOffsetMax = 1.0;
static constexpr double kConeTiles = 25.0;
static constexpr double kConeAhead = 13.0;
static constexpr double kBeamHeight = 10.0;
static constexpr double kBeamPitch = 50.0;
static constexpr double kBeamAngle = 45.0;
static constexpr double kBeamEdge = 6.0;
static constexpr double kBeamRange = 40.0;
static constexpr double kBeamNearest = 1.0;

// CameraRig constants
static constexpr double kCamBodyMid = 0.85;
static constexpr double kCamDefaultDist = 30.0;
static constexpr double kCamVerticalRate = 12.0;
static constexpr double kCamJump = 8.0;
static constexpr double kCamClearance = 1.25;
static constexpr double kCamSightClearance = 0.25;
static constexpr double kCamLiftEase = 3.0;
static constexpr double kCamFollowRate = 8.0;
static constexpr double kCamMaxPitch = 85.0;
static constexpr double kCamOrthoScale = 0.65;
static constexpr double kCamEyeHeight = 1.55;
static constexpr double kCamFirstPersonFov = 75.0;
static constexpr double kCamZoomShiftMax = 0.3;
static constexpr double kCamZoomReachMax = 2.0;
static constexpr double kCamZoomShiftKeep = 0.05;
static constexpr double kCamFactorioPitch = 48.0;
static constexpr double kCamFactorioPxPerTile = 32.0;

struct GaitParams {
	double loop;
	double drop;
	double squash;
	double rise;
	double thigh;
	double knee;
	double lean;
	double arm;
	double twist;
	double shoulders;
	double roll;
	double sway;
	double centre;
};

static constexpr GaitParams kPlainGait = {
	kRunLoop, 0.1, 0.05, 0.035, 1.0, 2.05, 0.16, 1.25, 0.14, 0.22, 0.05, 0.022, 0.04
};
static constexpr GaitParams kMechGait = {
	kMechRunLoop, 0.17, 0.06, 0.03, 0.8, 1.25, 0.24, 0.55, 0.1, 0.12, 0.035, 0.04, 0.08
};

struct JointLimit {
	const char *name;
	double min_x, min_y, min_z;
	double max_x, max_y, max_z;
};

static constexpr JointLimit kJoints[] = {
	{ "root", -0.6, -1.0, -0.5, 0.6, 1.0, 0.5 },
	{ "spine", -0.9, -1.3, -0.5, 0.7, 1.3, 0.5 },
	{ "head", -0.7, -1.4, -0.5, 0.8, 1.4, 0.5 },
	{ "upper_arm_r", -1.6, -0.8, -0.6, 3.2, 0.8, 1.6 },
	{ "upper_arm_l", -1.6, -0.8, -1.6, 3.2, 0.8, 0.6 },
	{ "forearm_r", -0.5, -0.5, -0.2, 2.6, 0.5, 0.2 },
	{ "forearm_l", -0.5, -0.5, -0.2, 2.6, 0.5, 0.2 },
	{ "thigh_r", -1.2, -0.5, -0.3, 2.0, 0.5, 0.9 },
	{ "thigh_l", -1.2, -0.5, -0.9, 2.0, 0.5, 0.3 },
	{ "shin_r", -2.7, -0.2, -0.2, 0.5, 0.2, 0.2 },
	{ "shin_l", -2.7, -0.2, -0.2, 0.5, 0.2, 0.2 },
};

static inline double clamp_d(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

static inline double lerp_d(double a, double b, double t) {
	return a + (b - a) * t;
}

static inline double fposmod_d(double x, double y) {
	if (y <= 0.0) {
		return 0.0;
	}
	double r = std::fmod(x, y);
	return r < 0.0 ? r + y : r;
}

static inline double wrapf_d(double v, double lo, double hi) {
	double range = hi - lo;
	return range > 0.0 ? lo + fposmod_d(v - lo, range) : lo;
}

static inline double lerp_angle_d(double from, double to, double weight) {
	double diff = fposmod_d(to - from, kTau);
	double shortest = fposmod_d(2.0 * diff, kTau) - diff;
	return from + shortest * weight;
}

static inline double move_toward_d(double from, double to, double delta) {
	double d = to - from;
	if (std::abs(d) <= delta) {
		return to;
	}
	return from + (d > 0.0 ? delta : -delta);
}

static inline double smoothstep_d(double edge0, double edge1, double x) {
	double span = edge1 - edge0;
	if (std::abs(span) < 1e-12) {
		return x >= edge1 ? 1.0 : 0.0;
	}
	double t = clamp_d((x - edge0) / span, 0.0, 1.0);
	return t * t * (3.0 - 2.0 * t);
}

static inline int64_t clamp_i(int64_t v, int64_t lo, int64_t hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

static inline int64_t channels_of(int64_t fmt) {
	if (fmt == Image::FORMAT_RGBF) {
		return 3;
	}
	return fmt == Image::FORMAT_RGF ? 2 : 1;
}

static inline Vector3 limit_vec3_length(const Vector3 &v, double max_len) {
	double len = (double)v.length();
	if (len > max_len && len > 1e-12) {
		return v * (real_t)(max_len / len);
	}
	return v;
}

} // namespace

CharacterRigNative::CharacterRigNative()
		: sn_data("data"),
		  sn_gain("gain"),
		  sn_pos("pos"),
		  sn_rot_y("rot_y"),
		  sn_clear_zoom("clear_zoom"),
		  sn_move("move"),
		  sn_shift_goal("shift_goal"),
		  sn_shift_from("shift_from"),
		  sn_has_hit("has_hit") {
	st_mine_clock = kMineLoop * 0.35;
}

bool CharacterRigNative::pose_setup(const PackedStringArray &p_names, const PackedInt32Array &p_parents,
		const PackedVector3Array &p_heads, const PackedVector3Array &p_tails) {
	bones.clear();
	bone_index.clear();
	bone_turns.clear();
	bone_skins.clear();
	geo_valid = false;

	const int64_t n = std::min({ p_names.size(), p_parents.size(), p_heads.size(), p_tails.size() });
	if (n <= 0) {
		cache_bone_indices();
		return false;
	}
	bones.resize((size_t)n);
	bone_turns.assign((size_t)n, Vector3());
	bone_skins.assign((size_t)n, Transform3D());

	for (int64_t i = 0; i < n; i++) {
		BoneDef &bd = bones[(size_t)i];
		bd.name = p_names[i];
		bd.parent = p_parents[i];
		bd.head = p_heads[i];
		bd.tail = p_tails[i];
		std::string key = bd.name.utf8().get_data();
		bone_index[key] = (int)i;
		for (const JointLimit &jl : kJoints) {
			if (key == jl.name) {
				bd.has_joint_limit = true;
				bd.joint_min = Vector3((real_t)jl.min_x, (real_t)jl.min_y, (real_t)jl.min_z);
				bd.joint_max = Vector3((real_t)jl.max_x, (real_t)jl.max_y, (real_t)jl.max_z);
				break;
			}
		}
	}
	cache_bone_indices();
	ensure_geometry();
	pose_compute();
	return true;
}

void CharacterRigNative::cache_bone_indices() {
	auto find = [this](const char *n) -> int {
		auto it = bone_index.find(n);
		return it != bone_index.end() ? it->second : -1;
	};
	idx_root = find("root");
	idx_spine = find("spine");
	idx_head = find("head");
	idx_upper_arm_r = find("upper_arm_r");
	idx_upper_arm_l = find("upper_arm_l");
	idx_forearm_r = find("forearm_r");
	idx_forearm_l = find("forearm_l");
	idx_thigh_r = find("thigh_r");
	idx_thigh_l = find("thigh_l");
	idx_shin_r = find("shin_r");
	idx_shin_l = find("shin_l");
}

void CharacterRigNative::ensure_geometry() {
	if (geo_valid || idx_thigh_r < 0 || idx_thigh_l < 0 || idx_shin_r < 0 || idx_shin_l < 0) {
		return;
	}
	auto read_side = [&](int thigh_idx, int shin_idx, double &a_t, double &a_s) {
		const Vector3 hip = bones[(size_t)thigh_idx].head;
		const Vector3 knee = bones[(size_t)thigh_idx].tail;
		const Vector3 foot = bones[(size_t)shin_idx].tail;
		geo_l1 = std::hypot((double)(knee.z - hip.z), (double)(knee.y - hip.y));
		geo_l2 = std::hypot((double)(foot.z - knee.z), (double)(foot.y - knee.y));
		a_t = std::atan2(-(double)(knee.z - hip.z), (double)(hip.y - knee.y));
		a_s = std::atan2(-(double)(foot.z - knee.z), (double)(knee.y - foot.y));
		geo_hip = (double)hip.y;
		geo_foot = (double)foot.y;
	};
	read_side(idx_thigh_r, idx_shin_r, geo_a_tr, geo_a_sr);
	read_side(idx_thigh_l, idx_shin_l, geo_a_tl, geo_a_sl);
	geo_valid = true;
}

void CharacterRigNative::pose_clear() {
	std::fill(bone_turns.begin(), bone_turns.end(), Vector3());
	root_offset = Vector3();
	body_turn = Basis();
}

void CharacterRigNative::pose_add(int p_idx, const Vector3 &p_turn, double p_amount) {
	if (p_idx >= 0 && p_idx < (int)bone_turns.size()) {
		bone_turns[(size_t)p_idx] += p_turn * (real_t)p_amount;
	}
}

void CharacterRigNative::pose_add_name(const String &p_name, const Vector3 &p_turn, double p_amount) {
	auto it = bone_index.find(p_name.utf8().get_data());
	if (it != bone_index.end()) {
		pose_add(it->second, p_turn, p_amount);
	}
}

void CharacterRigNative::pose_set_root(const Vector3 &p_root_offset, const Basis &p_body_turn, const Vector3 &p_body_pivot) {
	root_offset = p_root_offset;
	body_turn = p_body_turn;
	body_pivot = p_body_pivot;
}

void CharacterRigNative::pose_compute() {
	const Transform3D root = Transform3D(Basis(), root_offset) *
			Transform3D(body_turn, body_pivot - body_turn.xform(body_pivot));
	const size_t n = bones.size();
	if (bone_skins.size() != n) {
		bone_skins.resize(n);
	}
	for (size_t i = 0; i < n; i++) {
		const Basis r = Basis::from_euler(bone_turns[i]);
		const Vector3 &h = bones[i].head;
		const Transform3D local(r, h - r.xform(h));
		const int p = bones[i].parent;
		if (p >= 0 && (size_t)p < i) {
			bone_skins[i] = bone_skins[(size_t)p] * local;
		} else if (p >= 0 && (size_t)p < n) {
			bone_skins[i] = bone_skins[(size_t)p] * local;
		} else {
			bone_skins[i] = root * local;
		}
	}
}

TypedArray<Vector4> CharacterRigNative::pose_rows() const {
	TypedArray<Vector4> out;
	out.resize(MAX_SHADER_BONES * 3);
	const size_t n = bone_skins.size();
	for (int i = 0; i < MAX_SHADER_BONES; i++) {
		const Transform3D m = ((size_t)i < n) ? bone_skins[(size_t)i] : Transform3D();
		const Basis &b = m.basis;
		for (int r = 0; r < 3; r++) {
			out[i * 3 + r] = Vector4(b.rows[r].x, b.rows[r].y, b.rows[r].z, m.origin[r]);
		}
	}
	return out;
}

Vector3 CharacterRigNative::pose_point(int p_idx, const Vector3 &p_rest) const {
	if (p_idx < 0 || p_idx >= (int)bone_skins.size()) {
		return p_rest;
	}
	return bone_skins[(size_t)p_idx].xform(p_rest);
}

Transform3D CharacterRigNative::pose_frame(int p_idx, const Transform3D &p_rest) const {
	if (p_idx < 0 || p_idx >= (int)bone_skins.size()) {
		return p_rest;
	}
	return bone_skins[(size_t)p_idx] * p_rest;
}

Vector3 CharacterRigNative::pose_head_of(int p_idx) const {
	if (p_idx < 0 || p_idx >= (int)bones.size()) {
		return Vector3();
	}
	return bones[(size_t)p_idx].head;
}

Vector3 CharacterRigNative::pose_tail_of(int p_idx) const {
	if (p_idx < 0 || p_idx >= (int)bones.size()) {
		return Vector3();
	}
	return bones[(size_t)p_idx].tail;
}

int CharacterRigNative::pose_bone_index(const String &p_name) const {
	auto it = bone_index.find(p_name.utf8().get_data());
	return it != bone_index.end() ? it->second : -1;
}

PackedVector3Array CharacterRigNative::pose_turns() const {
	PackedVector3Array out;
	out.resize((int64_t)bone_turns.size());
	Vector3 *w = out.ptrw();
	for (size_t i = 0; i < bone_turns.size(); i++) {
		w[i] = bone_turns[i];
	}
	return out;
}

void CharacterRigNative::pose_set_turns(const PackedVector3Array &p_turns) {
	const int64_t n = std::min((int64_t)bone_turns.size(), p_turns.size());
	const Vector3 *r = p_turns.ptr();
	for (int64_t i = 0; i < n; i++) {
		bone_turns[(size_t)i] = r[i];
	}
}

Array CharacterRigNative::pose_skins() const {
	Array out;
	out.resize((int64_t)bone_skins.size());
	for (size_t i = 0; i < bone_skins.size(); i++) {
		out[(int64_t)i] = bone_skins[i];
	}
	return out;
}

// --- CharacterAnim ---

void CharacterRigNative::set_anim_inputs(bool p_running, bool p_mining, bool p_aiming, bool p_firing,
		double p_aim_twist, bool p_dead, bool p_mech, const Vector3 &p_extra_offset,
		bool p_flying, double p_flight_height, bool p_descending) {
	anim_running = p_running;
	anim_mining = p_mining;
	anim_aiming = p_aiming;
	anim_firing = p_firing;
	anim_aim_twist = p_aim_twist;
	anim_dead = p_dead;
	anim_mech = p_mech;
	anim_extra_offset = p_extra_offset;
	anim_flying = p_flying;
	anim_flight_height = p_flight_height;
	anim_descending = p_descending;
}

void CharacterRigNative::set_pose_layer(const PackedInt32Array &p_bones, const PackedVector3Array &p_turns,
		const PackedFloat32Array &p_weights, const PackedByteArray &p_replace) {
	const int64_t n = std::min({ p_bones.size(), p_turns.size(), p_weights.size(), p_replace.size() });
	pose_layer.resize((size_t)n);
	const int32_t *b = p_bones.ptr();
	const Vector3 *t = p_turns.ptr();
	const float *w = p_weights.ptr();
	const uint8_t *rp = p_replace.ptr();
	for (int64_t i = 0; i < n; i++) {
		pose_layer[(size_t)i] = { b[i], t[i], (double)w[i], rp[i] != 0 };
	}
}

void CharacterRigNative::anim_kick(double p_strength) {
	st_kicked = true;
	st_recoil = 1.0;
	st_kick = p_strength;
}

Vector2 CharacterRigNative::leg_ik(double p_l1, double p_l2, double p_x, double p_y) {
	const double len = std::hypot(p_x, p_y);
	const double r = clamp_d(len, std::abs(p_l1 - p_l2) + 0.01, std::max(0.02, (p_l1 + p_l2) * 0.999));
	const double alpha = std::atan2(p_x, -p_y);
	const double denom1 = std::max(1e-6, 2.0 * p_l1 * r);
	const double denom2 = std::max(1e-6, 2.0 * p_l1 * p_l2);
	const double beta = std::acos(clamp_d((p_l1 * p_l1 + r * r - p_l2 * p_l2) / denom1, -1.0, 1.0));
	const double inner = std::acos(clamp_d((p_l1 * p_l1 + p_l2 * p_l2 - r * r) / denom2, -1.0, 1.0));
	const double thigh = alpha + beta;
	return Vector2((real_t)thigh, (real_t)(thigh - (kPi - inner)));
}

double CharacterRigNative::hermite_curve(const PackedVector2Array &p_keys, double p_s) {
	const int64_t n = p_keys.size();
	if (n <= 0) {
		return 0.0;
	}
	if (n == 1) {
		return (double)p_keys[0].y;
	}
	const Vector2 *k = p_keys.ptr();
	int64_t i = 0;
	while (i < n - 2 && p_s > (double)k[i + 1].x) {
		i++;
	}
	const double t0 = (double)k[i].x;
	const double t1 = (double)k[i + 1].x;
	const double v0 = (double)k[i].y;
	const double v1 = (double)k[i + 1].y;
	const double h = std::max(t1 - t0, 0.0001);
	double m0 = v1 - v0;
	if (i > 0) {
		const double span = t1 - (double)k[i - 1].x;
		m0 = (v1 - (double)k[i - 1].y) / (std::abs(span) > 1e-6 ? span : 1e-6) * h;
	}
	double m1 = v1 - v0;
	if (i + 2 < n) {
		const double span = (double)k[i + 2].x - t0;
		m1 = ((double)k[i + 2].y - v0) / (std::abs(span) > 1e-6 ? span : 1e-6) * h;
	}
	const double f = clamp_d((p_s - t0) / h, 0.0, 1.0);
	const double f2 = f * f;
	const double f3 = f2 * f;
	return (2.0 * f3 - 3.0 * f2 + 1.0) * v0 + (f3 - 2.0 * f2 + f) * m0 + (-2.0 * f3 + 3.0 * f2) * v1 + (f3 - f2) * m1;
}

static double curve_arr(const double (*p_keys)[2], int p_n, double p_s) {
	int i = 0;
	while (i < p_n - 2 && p_s > p_keys[i + 1][0]) {
		i++;
	}
	const double t0 = p_keys[i][0];
	const double t1 = p_keys[i + 1][0];
	const double v0 = p_keys[i][1];
	const double v1 = p_keys[i + 1][1];
	const double h = std::max(t1 - t0, 0.0001);
	double m0 = v1 - v0;
	if (i > 0) {
		const double span = t1 - p_keys[i - 1][0];
		m0 = (v1 - p_keys[i - 1][1]) / (std::abs(span) > 1e-6 ? span : 1e-6) * h;
	}
	double m1 = v1 - v0;
	if (i + 2 < p_n) {
		const double span = p_keys[i + 2][0] - t0;
		m1 = (p_keys[i + 2][1] - v0) / (std::abs(span) > 1e-6 ? span : 1e-6) * h;
	}
	const double f = clamp_d((p_s - t0) / h, 0.0, 1.0);
	const double f2 = f * f;
	const double f3 = f2 * f;
	return (2.0 * f3 - 3.0 * f2 + 1.0) * v0 + (f3 - 2.0 * f2 + f) * m0 + (-2.0 * f3 + 3.0 * f2) * v1 + (f3 - f2) * m1;
}

double CharacterRigNative::loop_length() const {
	const double base = anim_mech ? kMechGait.loop : kPlainGait.loop;
	const double f = std::max(st_gait, 0.05);
	return base * f / clamp_d(std::sqrt(f), kCadenceMin, kCadenceMax);
}

void CharacterRigNative::air_step(double p_delta) {
	st_air_t += p_delta;
	switch (out_air_state) {
		case AIR_GROUND:
			if (anim_flying && !anim_descending && !anim_dead) {
				out_air_state = AIR_TAKE_OFF;
				st_air_t = 0.0;
			}
			break;
		case AIR_TAKE_OFF:
			if (!anim_flying) {
				out_air_state = AIR_LANDING;
				st_air_t = kLanding * (1.0 - std::min(st_air_t / kTakeOff, 1.0)) * 0.5;
			} else if (st_air_t >= kTakeOff) {
				out_air_state = AIR_IN_AIR;
			}
			break;
		case AIR_IN_AIR:
			if (!anim_flying || (anim_descending && anim_flight_height < kLandFrom)) {
				out_air_state = AIR_LANDING;
				st_air_t = 0.0;
			}
			break;
		case AIR_LANDING:
			if (anim_flying && !anim_descending && st_air_t < kLanding * 0.5) {
				out_air_state = AIR_TAKE_OFF;
				st_air_t = kTakeOff * 0.4;
			} else if (st_air_t >= kLanding) {
				out_air_state = AIR_GROUND;
			}
			break;
	}
	const double k = st_air_t / (out_air_state == AIR_TAKE_OFF ? kTakeOff : kLanding);
	switch (out_air_state) {
		case AIR_GROUND:
			st_lift = 0.0;
			out_thrust = 0.0;
			break;
		case AIR_TAKE_OFF:
			st_lift = smoothstep_d(0.3, 0.8, k);
			out_thrust = smoothstep_d(0.25, 0.4, k);
			break;
		case AIR_IN_AIR:
			st_lift = 1.0;
			out_thrust = 0.6 + 0.3 * clamp_d(std::abs(st_speed) / kRunSpeed, 0.0, 1.0);
			break;
		case AIR_LANDING:
			st_lift = 1.0 - smoothstep_d(0.15, 0.5, k);
			out_thrust = 0.7 * (1.0 - smoothstep_d(0.35, 0.6, k));
			break;
	}
}

double CharacterRigNative::air_weight() const {
	switch (out_air_state) {
		case AIR_TAKE_OFF:
			return smoothstep_d(0.35, 1.0, st_air_t / kTakeOff);
		case AIR_IN_AIR:
			return 1.0;
		case AIR_LANDING:
			return 1.0 - smoothstep_d(0.0, 0.5, st_air_t / kLanding);
		default:
			return 0.0;
	}
}

void CharacterRigNative::settle_phase(double p_delta) {
	const double u = st_run_phase / kTau;
	const double dir = st_phase_rate >= 0.0 ? 1.0 : -1.0;
	const double t0 = st_duty * 0.5;
	const double t1 = st_duty * 0.5 + 0.5;
	const double best = std::min(fposmod_d((t0 - u) * dir, 1.0), fposmod_d((t1 - u) * dir, 1.0));
	if (best < 0.002 || best > 0.6) {
		return;
	}
	const double step = std::min(best, std::abs(st_phase_rate) / kTau * 0.6 * p_delta);
	st_run_phase = fposmod_d(st_run_phase + dir * step * kTau, kTau);
}

CharacterRigNative::GaitData CharacterRigNative::build_gait() const {
	const GaitParams &p = anim_mech ? kMechGait : kPlainGait;
	GaitData q;
	q.l1 = geo_l1;
	q.l2 = geo_l2;
	q.hip = geo_hip;
	q.foot = geo_foot;
	q.centre = p.centre;
	q.g = clamp_d(st_gait, 0.0, 1.6);
	const double g1 = std::min(q.g, 1.0);
	const bool back = st_speed < -0.5;
	q.drop = p.drop * clamp_d(q.g * 1.5, 0.3, 1.0);
	const double height = q.hip - q.drop - q.foot;
	const double reach = (q.l1 + q.l2) * 0.96;
	const double half = std::sqrt(std::max(reach * reach - height * height, 0.0025));
	const double stride_max = 2.0 * std::max(half - q.centre, 0.05);
	const double loop = loop_length();
	q.duty = clamp_d(stride_max / std::max(loop, 1e-6), kDutyMin, kDutyMax);
	q.stride = std::min(stride_max, q.duty * loop);
	q.td = leg_ik(q.l1, q.l2, q.centre + q.stride * 0.5, q.foot - (q.hip - q.drop));
	q.off = leg_ik(q.l1, q.l2, q.centre - q.stride * 0.5, q.foot - (q.hip - q.drop));
	const double td_bend = (double)q.td.x - (double)q.td.y;
	const double off_bend = (double)q.off.x - (double)q.off.y;
	const double reach_k = g1 * (back ? 0.55 : 1.0);
	const double peak = lerp_d((double)q.td.x, p.thigh * (1.0 + 0.12 * std::max(q.g - 1.0, 0.0)), reach_k);
	const double knee = lerp_d(td_bend + 0.25, p.knee * (back ? 0.6 : 1.0), g1);
	q.thigh_keys[0][0] = 0.0;
	q.thigh_keys[0][1] = (double)q.off.x;
	q.thigh_keys[1][0] = 0.3;
	q.thigh_keys[1][1] = lerp_d((double)q.off.x, peak, 0.5);
	q.thigh_keys[2][0] = 0.68;
	q.thigh_keys[2][1] = peak;
	q.thigh_keys[3][0] = 1.0;
	q.thigh_keys[3][1] = (double)q.td.x;

	q.bend_keys[0][0] = 0.0;
	q.bend_keys[0][1] = off_bend;
	q.bend_keys[1][0] = 0.3;
	q.bend_keys[1][1] = knee;
	q.bend_keys[2][0] = 0.62;
	q.bend_keys[2][1] = lerp_d(td_bend, knee, 0.45);
	q.bend_keys[3][0] = 0.86;
	q.bend_keys[3][1] = td_bend * 0.5 + 0.04;
	q.bend_keys[4][0] = 1.0;
	q.bend_keys[4][1] = td_bend;
	return q;
}

Vector2 CharacterRigNative::gait_bounce(const GaitData &p_q, double p_u) const {
	const double h = fposmod_d(p_u, 0.5);
	if (h < p_q.duty) {
		return Vector2((real_t)std::sin(kPi * h / std::max(p_q.duty, 1e-6)), 0.0f);
	}
	return Vector2(0.0f, (real_t)std::sin(kPi * (h - p_q.duty) / std::max(0.5 - p_q.duty, 1e-6)));
}

Vector2 CharacterRigNative::gait_leg(const GaitData &p_q, double p_u, double p_body_y) const {
	const double u = fposmod_d(p_u, 1.0);
	if (u < p_q.duty) {
		const double s = u / std::max(p_q.duty, 1e-6);
		return leg_ik(p_q.l1, p_q.l2, p_q.centre + p_q.stride * (0.5 - s), p_q.foot - (p_q.hip + p_body_y));
	}
	const double sw = (u - p_q.duty) / std::max(1.0 - p_q.duty, 1e-6);
	const double thigh = curve_arr(p_q.thigh_keys, 4, sw);
	return Vector2((real_t)thigh, (real_t)(thigh - curve_arr(p_q.bend_keys, 5, sw)));
}

double CharacterRigNative::gait_body_y(const GaitData &p_q, double p_u) const {
	const GaitParams &p = anim_mech ? kMechGait : kPlainGait;
	const Vector2 b = gait_bounce(p_q, p_u);
	const double g1 = std::min(p_q.g, 1.0);
	return -p_q.drop - p.squash * (double)b.x * g1 + p.rise * (double)b.y * g1;
}

void CharacterRigNative::apply_idle(double p_body, double p_upper) {
	const double b = std::sin(st_t / kIdleLoop * kTau);
	const double u = p_body * p_upper;
	root_offset.y += (real_t)(0.006 * b * p_body);
	pose_add(idx_spine, Vector3((real_t)(0.015 * b - 0.02), 0.0f, 0.0f), u);
	pose_add(idx_head, Vector3((real_t)(-0.02 * b), (real_t)(0.03 * std::sin(st_t / kIdleLoop * kPi)), 0.0f), u);
	pose_add(idx_upper_arm_r, Vector3(0.04f, 0.0f, (real_t)(0.05 + 0.025 * b)), u);
	pose_add(idx_upper_arm_l, Vector3(0.04f, 0.0f, (real_t)(-0.05 - 0.025 * b)), u);
	pose_add(idx_forearm_r, Vector3((real_t)(0.15 + 0.03 * b), 0.0f, 0.0f), u);
	pose_add(idx_forearm_l, Vector3((real_t)(0.15 + 0.03 * b), 0.0f, 0.0f), u);
	pose_add(idx_shin_r, Vector3(-0.05f, 0.0f, 0.0f), p_body);
	pose_add(idx_thigh_r, Vector3(0.05f, 0.0f, 0.0f), p_body);
	pose_add(idx_shin_l, Vector3(-0.05f, 0.0f, 0.0f), p_body);
	pose_add(idx_thigh_l, Vector3(0.05f, 0.0f, 0.0f), p_body);
}

void CharacterRigNative::apply_run(double p_w, double p_upper) {
	if (p_w <= 0.0 || idx_thigh_r < 0) {
		return;
	}
	ensure_geometry();
	const GaitParams &p = anim_mech ? kMechGait : kPlainGait;
	const GaitData q = build_gait();
	st_duty = q.duty;
	const double u = st_run_phase / kTau;
	const double by = gait_body_y(q, u);
	const Vector2 r_leg = gait_leg(q, u, by);
	const Vector2 l_leg = gait_leg(q, u + 0.5, by);
	{
		const double tr = (double)r_leg.x - geo_a_tr;
		pose_add(idx_thigh_r, Vector3((real_t)tr, 0.0f, 0.0f), p_w);
		pose_add(idx_shin_r, Vector3((real_t)((double)r_leg.y - geo_a_sr - tr), 0.0f, 0.0f), p_w);
		const double tl = (double)l_leg.x - geo_a_tl;
		pose_add(idx_thigh_l, Vector3((real_t)tl, 0.0f, 0.0f), p_w);
		pose_add(idx_shin_l, Vector3((real_t)((double)l_leg.y - geo_a_sl - tl), 0.0f, 0.0f), p_w);
	}
	const Vector2 b = gait_bounce(q, u);
	const double g1 = std::min(q.g, 1.0);
	const bool right_down = fposmod_d(u, 1.0) < 0.5;
	const double stance = (double)b.x * (right_down ? 1.0 : -1.0);
	root_offset.y += (real_t)(by * p_w);
	root_offset.x += (real_t)(p.sway * stance * g1 * p_w);
	const Vector2 lag_r = gait_leg(q, u - 0.07, by);
	const Vector2 lag_l = gait_leg(q, u + 0.43, by);
	const double swing = ((double)r_leg.x - (double)l_leg.x) * 0.5;
	const double swing_late = ((double)lag_r.x - (double)lag_l.x) * 0.5;
	const double pelvis = p.twist * swing * g1;
	const double roll = p.roll * stance * g1;
	pose_add(idx_root, Vector3(0.0f, (real_t)pelvis, (real_t)roll), p_w);
	const double u_w = p_w * p_upper;
	double lean = p.lean * g1 + clamp_d(st_accel * 0.012, -0.1, 0.16);
	if (st_speed < -0.5) {
		lean = -0.05 * g1;
	}
	const double shoulders = -pelvis - p.shoulders * swing_late * g1;
	pose_add(idx_spine, Vector3((real_t)(-lean), 0.0f, (real_t)(-roll * 0.8)), p_w);
	pose_add(idx_spine, Vector3(0.0f, (real_t)shoulders, 0.0f), u_w);
	pose_add(idx_head, Vector3((real_t)(lean * 0.75), (real_t)(-(pelvis + shoulders * p_upper) * 0.9), (real_t)(-roll * 0.2)), p_w);
	const double arm = -swing_late * p.arm / 0.7;
	if (anim_mech) {
		pose_add(idx_upper_arm_r, Vector3(0.5f, 0.0f, 0.0f), u_w);
		pose_add(idx_forearm_r, Vector3(-0.3f, 0.0f, 0.0f), u_w);
		pose_add(idx_upper_arm_l, Vector3((real_t)(-0.2 - arm * 0.6), 0.0f, -0.05f), u_w);
		pose_add(idx_forearm_l, Vector3((real_t)(0.5 + 0.2 * std::max(-arm, 0.0)), 0.0f, 0.0f), u_w);
		return;
	}
	const Vector2 late_r = gait_leg(q, u - 0.14, by);
	const Vector2 late_l = gait_leg(q, u + 0.36, by);
	const double late = -((double)late_r.x - (double)late_l.x) * 0.5 / 0.7;
	pose_add(idx_upper_arm_r, Vector3((real_t)(-0.3 + 0.75 * arm * g1), 0.0f, 0.14f), u_w);
	pose_add(idx_upper_arm_l, Vector3((real_t)(-0.3 - 0.75 * arm * g1), 0.0f, -0.14f), u_w);
	pose_add(idx_forearm_r, Vector3((real_t)(1.2 + (0.45 * std::max(late, 0.0) + 0.1) * g1), 0.0f, 0.0f), u_w);
	pose_add(idx_forearm_l, Vector3((real_t)(1.2 + (0.45 * std::max(-late, 0.0) + 0.1) * g1), 0.0f, 0.0f), u_w);
}

void CharacterRigNative::apply_crouch(double p_c, double p_w) {
	if (p_c <= 0.0) {
		return;
	}
	const double deep = anim_mech ? 0.24 : 0.13;
	root_offset.y += (real_t)(-deep * p_c * p_w);
	pose_add(idx_thigh_r, Vector3((real_t)(0.55 * p_c), 0.0f, 0.0f), p_w);
	pose_add(idx_thigh_l, Vector3((real_t)(0.5 * p_c), 0.0f, 0.0f), p_w);
	pose_add(idx_shin_r, Vector3((real_t)(-1.1 * p_c), 0.0f, 0.0f), p_w);
	pose_add(idx_shin_l, Vector3((real_t)(-1.0 * p_c), 0.0f, 0.0f), p_w);
	pose_add(idx_spine, Vector3((real_t)(-0.22 * p_c), 0.0f, 0.0f), p_w);
	pose_add(idx_head, Vector3((real_t)(0.15 * p_c), 0.0f, 0.0f), p_w);
}

void CharacterRigNative::apply_fly() {
	if (out_air_state == AIR_GROUND || idx_thigh_r < 0) {
		return;
	}
	ensure_geometry();
	const double a = air_weight();
	const double m = clamp_d(st_speed / kRunSpeed, -1.5, 1.5);
	const double fwd = std::max(m, 0.0);
	pose_add(idx_thigh_r, Vector3((real_t)(0.38 - 0.45 * fwd), 0.0f, 0.06f), a);
	pose_add(idx_shin_r, Vector3((real_t)(-0.7 - 0.35 * fwd), 0.0f, 0.0f), a);
	pose_add(idx_thigh_l, Vector3((real_t)(0.18 - 0.5 * fwd), 0.0f, -0.06f), a);
	pose_add(idx_shin_l, Vector3((real_t)(-0.5 - 0.45 * fwd), 0.0f, 0.0f), a);
	const double shake = std::sin(st_t / kAirShake * kTau);
	const double bob = std::sin(st_t / kHoverBob * kTau);
	root_offset.y += (real_t)((0.05 * bob + 0.008 * shake) * a);
	pose_add(idx_root, Vector3(0.0f, 0.0f, (real_t)(0.04 * std::sin(st_t * 1.7))), a);
	pose_add(idx_spine, Vector3((real_t)(0.03 * std::sin(st_t * 2.3) - 0.06), 0.0f, (real_t)(-0.03 * std::sin(st_t * 1.7))), a);
	pose_add(idx_upper_arm_l, Vector3(0.1f, 0.0f, -0.25f), a);
	pose_add(idx_upper_arm_r, Vector3(0.05f, 0.0f, 0.12f), a);
	const double lean = -0.3 * m * a;
	if (std::abs(lean) > 0.0001) {
		body_pivot = Vector3(0.0f, (real_t)geo_hip, 0.0f);
		body_turn = Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)lean) * body_turn;
	}
	if (out_air_state == AIR_TAKE_OFF) {
		const double k = st_air_t / kTakeOff;
		const double push = std::sin(kPi * clamp_d((k - 0.3) / 0.35, 0.0, 1.0));
		apply_crouch(std::sin(kPi * clamp_d(k / 0.4, 0.0, 1.0)), 1.0);
		pose_add(idx_spine, Vector3((real_t)(0.12 * push), 0.0f, 0.0f), 1.0);
		pose_add(idx_upper_arm_l, Vector3((real_t)(-0.4 * push), 0.0f, (real_t)(-0.2 * push)), 1.0);
	} else if (out_air_state == AIR_LANDING) {
		const double k = st_air_t / kLanding;
		const double reach = std::sin(kPi * clamp_d(k / 0.5, 0.0, 1.0));
		pose_add(idx_thigh_r, Vector3((real_t)(0.12 * reach), 0.0f, 0.0f), 1.0);
		pose_add(idx_thigh_l, Vector3((real_t)(0.05 * reach), 0.0f, 0.0f), 1.0);
		pose_add(idx_shin_r, Vector3((real_t)(-0.1 * reach), 0.0f, 0.0f), 1.0);
		pose_add(idx_shin_l, Vector3((real_t)(-0.1 * reach), 0.0f, 0.0f), 1.0);
		apply_crouch(std::sin(kPi * clamp_d((k - 0.42) / 0.58, 0.0, 1.0)), 1.0);
	}
}

void CharacterRigNative::apply_mine(double p_w, double p_legs) {
	static constexpr double kSwing[6][5] = {
		{ 0.0, 0.85, 0.15, -0.38, 0.12 },
		{ 0.18, 1.05, 0.45, -0.3, 0.08 },
		{ 0.52, 2.75, 1.55, 0.04, -0.22 },
		{ 0.64, 2.9, 1.7, 0.06, -0.25 },
		{ kMineStrike, 0.8, 0.1, -0.4, 0.14 },
		{ 1.0, 0.85, 0.15, -0.38, 0.12 },
	};
	const double u = fposmod_d(st_mine_clock / kMineLoop, 1.0);
	int k = 0;
	while (k < 4 && u > kSwing[k + 1][0]) {
		k++;
	}
	const double *a = kSwing[k];
	const double *b = kSwing[k + 1];
	double f = clamp_d((u - a[0]) / std::max(b[0] - a[0], 0.001), 0.0, 1.0);
	f = (k != 3) ? (f * f * (3.0 - 2.0 * f)) : (f * f);
	const double arm = lerp_d(a[1], b[1], f);
	const double fore = lerp_d(a[2], b[2], f);
	const double lean = lerp_d(a[3], b[3], f);
	const double twist = lerp_d(a[4], b[4], f);
	pose_add(idx_upper_arm_r, Vector3((real_t)arm, 0.0f, 0.18f), p_w);
	pose_add(idx_forearm_r, Vector3((real_t)fore, 0.0f, 0.0f), p_w);
	pose_add(idx_upper_arm_l, Vector3((real_t)(0.75 + 0.15 * lean), 0.0f, -0.05f), p_w);
	pose_add(idx_forearm_l, Vector3(1.0f, 0.0f, 0.0f), p_w);
	pose_add(idx_spine, Vector3((real_t)lean, (real_t)twist, 0.0f), p_w);
	pose_add(idx_head, Vector3((real_t)(-0.1 - 0.3 * lean), (real_t)(-0.5 * twist), 0.0f), p_w);
	const double l = p_w * p_legs;
	pose_add(idx_thigh_r, Vector3(0.38f, 0.0f, 0.06f), l);
	pose_add(idx_shin_r, Vector3(-0.42f, 0.0f, 0.0f), l);
	pose_add(idx_thigh_l, Vector3(-0.2f, 0.0f, -0.08f), l);
	pose_add(idx_shin_l, Vector3(-0.3f, 0.0f, 0.0f), l);
	root_offset.y += (real_t)((-0.06 + 0.02 * lean) * l);
}

void CharacterRigNative::apply_gun(double p_w, bool p_aimed) {
	const double lift = p_aimed ? 1.0 : 0.55;
	const double kick = p_aimed ? (0.07 * st_recoil * st_kick) : 0.0;
	pose_add(idx_upper_arm_r, Vector3((real_t)(1.38 * lift - kick), 0.0f, -0.12f), p_w);
	pose_add(idx_forearm_r, Vector3((real_t)(0.2 + (1.0 - lift) * 1.2), 0.0f, 0.0f), p_w);
	pose_add(idx_upper_arm_l, Vector3((real_t)(1.2 * lift - kick), 0.25f, 0.4f), p_w);
	pose_add(idx_forearm_l, Vector3((real_t)(0.55 + (1.0 - lift) * 0.9), 0.0f, 0.0f), p_w);
	pose_add(idx_spine, Vector3((real_t)(-0.08 + 0.4 * kick), (real_t)(st_twist * 0.75), 0.0f), p_w);
	pose_add(idx_head, Vector3(0.04f, (real_t)(st_twist * 0.25), 0.0f), p_w);
}

void CharacterRigNative::apply_die(double p_k) {
	const double f = p_k * p_k;
	const double back = 1.42 * f;
	body_pivot = Vector3(0.0f, 0.0f, 0.18f);
	body_turn = Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)back);
	root_offset.y += (real_t)(0.32 * f);
	const double w = clamp_d(p_k * 1.5, 0.0, 1.0);
	pose_add(idx_upper_arm_r, Vector3(0.9f, 0.0f, 1.0f), w);
	pose_add(idx_upper_arm_l, Vector3(0.5f, 0.0f, -1.2f), w);
	pose_add(idx_forearm_r, Vector3(0.6f, 0.0f, 0.0f), w);
	pose_add(idx_forearm_l, Vector3(0.3f, 0.0f, 0.0f), w);
	pose_add(idx_thigh_r, Vector3(0.45f, 0.0f, 0.1f), w);
	pose_add(idx_shin_r, Vector3(-0.6f, 0.0f, 0.0f), w);
	pose_add(idx_thigh_l, Vector3(0.15f, 0.0f, -0.15f), w);
	pose_add(idx_head, Vector3(0.25f, 0.4f, 0.0f), w);
}

void CharacterRigNative::apply_mech_idle(double p_body, double p_upper) {
	const double b = std::sin(st_t / kIdleLoop * kTau);
	root_offset.y += (real_t)(0.01 * b * p_body);
	pose_add(idx_spine, Vector3((real_t)(0.012 * b), 0.0f, 0.0f), p_body * p_upper);
	pose_add(idx_upper_arm_l, Vector3((real_t)(0.03 * b), 0.0f, 0.0f), p_body * p_upper);
}

void CharacterRigNative::apply_mech_mine(double p_w, double p_legs) {
	static constexpr double kMechStrikes[2] = { 10.0 / 27.0, 25.0 / 27.0 };
	const double u = fposmod_d(st_mine_clock / kMechMineLoop, 1.0);
	double reach = 1.0;
	for (double s : kMechStrikes) {
		reach = std::min(reach, std::abs(u - s));
	}
	reach = std::min(reach, std::abs(u + 1.0 - kMechStrikes[0]));
	const double up = smoothstep_d(0.0, 0.25, reach);
	pose_add(idx_upper_arm_l, Vector3((real_t)(-0.1 + 1.8 * up), 0.0f, (real_t)(-0.3 * up)), p_w);
	pose_add(idx_forearm_l, Vector3((real_t)(0.6 - 0.4 * up), 0.0f, 0.0f), p_w);
	pose_add(idx_spine, Vector3((real_t)(-0.25 + 0.15 * up), (real_t)(0.15 * up), 0.0f), p_w);
	const double l = p_w * p_legs;
	pose_add(idx_thigh_r, Vector3(0.3f, 0.0f, 0.0f), l);
	pose_add(idx_shin_r, Vector3(-0.4f, 0.0f, 0.0f), l);
	pose_add(idx_thigh_l, Vector3(0.2f, 0.0f, 0.0f), l);
	pose_add(idx_shin_l, Vector3(-0.35f, 0.0f, 0.0f), l);
	root_offset.y += (real_t)(-0.1 * l);
}

void CharacterRigNative::apply_mech_gun(double p_aim, double p_ready) {
	const double kick = 0.06 * st_recoil * p_aim;
	pose_add(idx_upper_arm_r, Vector3((real_t)(0.3 - kick), 0.0f, 0.0f), p_aim);
	pose_add(idx_upper_arm_r, Vector3(0.15f, 0.0f, 0.0f), p_ready);
	pose_add(idx_spine, Vector3(-0.05f, (real_t)(st_twist * 0.85), 0.0f), p_aim);
}

void CharacterRigNative::apply_pose_layer(double p_k) {
	if (p_k <= 0.0 || pose_layer.empty()) {
		return;
	}
	const int n_bones = (int)bone_turns.size();
	std::vector<uint8_t> touched((size_t)n_bones, 0);
	for (const PoseLayerEntry &e : pose_layer) {
		if (e.bone < 0 || e.bone >= n_bones) {
			continue;
		}
		const double w = e.weight * p_k;
		if (w <= 0.0) {
			continue;
		}
		Vector3 &t = bone_turns[(size_t)e.bone];
		if (e.replace) {
			t = t.lerp(e.turn, (real_t)w);
		} else {
			t += e.turn * (real_t)w;
		}
		touched[(size_t)e.bone] = 1;
	}
	for (int i = 0; i < n_bones; i++) {
		if (touched[(size_t)i] && bones[(size_t)i].has_joint_limit) {
			bone_turns[(size_t)i] = bone_turns[(size_t)i].clamp(bones[(size_t)i].joint_min, bones[(size_t)i].joint_max);
		}
	}
}

TypedArray<Vector4> CharacterRigNative::anim_step(double p_delta, double p_distance) {
	if (!std::isfinite(p_delta) || p_delta < 0.0) {
		p_delta = 0.0;
	}
	const double safe_dist = std::isfinite(p_distance) ? p_distance : 0.0;
	const double safe_twist = std::isfinite(anim_aim_twist) ? anim_aim_twist : 0.0;
	st_t += p_delta;
	const double dt = std::max(p_delta, 0.0001);
	const double ks = 1.0 - std::exp(-dt * 10.0);
	const double before = st_speed;
	st_speed += (clamp_d(safe_dist / dt, -90.0, 90.0) - st_speed) * ks;
	st_accel += ((st_speed - before) / dt - st_accel) * ks;
	if (anim_running && !anim_dead) {
		st_gait = std::abs(st_speed) / kRunSpeed;
	} else {
		st_gait = move_toward_d(st_gait, 0.0, dt * 1.5);
	}
	air_step(p_delta);
	const bool in_air = out_air_state != AIR_GROUND;
	if (anim_running && !anim_dead && !in_air) {
		const double turn = safe_dist / std::max(loop_length(), 1e-6) * kTau;
		const int half = (int)std::floor(st_run_phase / kPi);
		st_run_phase = fposmod_d(st_run_phase + turn, kTau);
		const int now_half = (int)std::floor(st_run_phase / kPi);
		if (now_half != half) {
			out_footfalls += 1;
			out_right_foot = (turn > 0.0 ? now_half : half) == 0;
		}
		if (std::abs(turn) > 0.00001) {
			st_phase_rate = turn / dt;
		}
	} else if (st_w_run > 0.01) {
		settle_phase(p_delta);
	}
	if (st_was_running && !anim_running && st_w_run > 0.3) {
		st_settle = 1.0;
	}
	st_was_running = anim_running;
	st_settle = std::max(0.0, st_settle - p_delta / kSettleSeconds);
	if (anim_aiming || anim_firing) {
		st_combat = kCombatSeconds;
	} else {
		st_combat = std::max(0.0, st_combat - p_delta);
	}
	const double k = 1.0 - std::exp(-p_delta * kBlendRate);
	auto blend = [](double &v, double goal, double rate) {
		v += (goal - v) * rate;
		if (v < 0.002) {
			v = 0.0;
		}
	};
	blend(st_w_run, (anim_running && !anim_dead && !in_air) ? 1.0 : 0.0,
			anim_running ? k : (1.0 - std::exp(-p_delta * kBlendRate * 0.6)));
	blend(st_w_mine, (anim_mining && !anim_running && !anim_dead && !anim_aiming) ? 1.0 : 0.0, k);
	blend(st_w_aim, (anim_aiming && !anim_dead) ? 1.0 : 0.0, k);
	blend(st_w_ready, (st_combat > 0.0 && !anim_aiming && !anim_mining && !anim_dead) ? 1.0 : 0.0, k);
	st_twist = lerp_angle_d(st_twist, anim_aiming ? clamp_d(safe_twist, -kMaxTwist, kMaxTwist) : 0.0, k);
	if (st_w_mine > 0.01) {
		const double prev_u = fposmod_d(st_mine_clock / kMineLoop, 1.0);
		st_mine_clock += p_delta;
		const double next_u = fposmod_d(st_mine_clock / kMineLoop, 1.0);
		if (prev_u < kMineStrike && (next_u >= kMineStrike || next_u < prev_u)) {
			out_mine_strike_hit = true;
		}
	} else {
		st_mine_clock = kMineLoop * 0.35;
		out_mine_strike_hit = false;
	}
	st_fall = move_toward_d(st_fall, anim_dead ? 1.0 : 0.0, anim_dead ? (p_delta / kFallSeconds) : (p_delta * 2.0));
	st_recoil = std::max(0.0, st_recoil - p_delta * 12.0);
	if (anim_firing && !st_kicked && std::fmod(st_t, 0.25) < p_delta) {
		st_recoil = 1.0;
	}
	out_pickaxe_shown = st_w_mine > 0.3 && !anim_mech;
	out_gun_shown = (st_w_aim + st_w_ready) > 0.3 && st_w_mine <= 0.3 && !anim_mech;

	pose_clear();
	const double run = st_w_run;
	const double action = clamp_d(st_w_mine + st_w_aim + st_w_ready, 0.0, 1.0);
	if (anim_mech) {
		apply_mech_idle(1.0 - run, 1.0 - action);
		apply_run(run, 1.0 - action);
		if (st_w_mine > 0.0) {
			apply_mech_mine(st_w_mine, 1.0 - run);
		}
		if (st_w_aim + st_w_ready > 0.0) {
			apply_mech_gun(st_w_aim, st_w_ready);
		}
	} else {
		apply_idle(1.0 - run, 1.0 - action);
		apply_run(run, 1.0 - action);
		if (st_w_mine > 0.0) {
			apply_mine(st_w_mine, 1.0 - run);
		}
		if (st_w_aim > 0.0) {
			apply_gun(st_w_aim, true);
		}
		if (st_w_ready > 0.0) {
			apply_gun(st_w_ready, false);
		}
	}
	if (st_settle > 0.0) {
		apply_crouch(0.35 * std::sin(kPi * (1.0 - st_settle)) * (1.0 - air_weight()), 1.0);
	}
	apply_fly();
	root_offset.y += (real_t)(anim_flight_height * st_lift);
	root_offset += anim_extra_offset;
	if (!pose_layer.empty()) {
		apply_pose_layer(1.0 - st_fall);
	}
	if (st_fall > 0.0) {
		apply_die(st_fall);
	}
	pose_compute();
	return pose_rows();
}

// --- Avatar API ---

void CharacterRigNative::avatar_snap(const Vector3 &p_pos) {
	av_samples.clear();
	av_smooth_set = false;
	av_offset = Vector3();
	av_last_goal = p_pos;
}

int CharacterRigNative::avatar_sample(double p_k, const Vector3 &p_at, double p_angle) {
	if (!std::isfinite(p_k) || !p_at.is_finite() || !std::isfinite(p_angle)) {
		return 0;
	}
	if (p_k < 0.0) {
		av_samples.clear();
		return -1;
	}
	int result = 1;
	size_t n = av_samples.size();
	if (n > 0 && p_k < av_samples[n - 1].k) {
		result = 2;
	}
	if (n > 0) {
		const double dist = (double)p_at.distance_to(av_samples[n - 1].spot);
		if (!(dist <= 8.0) || !(p_k - av_samples[n - 1].k <= 60.0) || !(p_k >= av_samples[n - 1].k)) {
			av_samples.clear();
			av_smooth_set = false;
			n = 0;
		}
	}
	if (n > 0 && p_k == av_samples[n - 1].k) {
		av_samples[n - 1].spot = p_at;
		av_samples[n - 1].angle = p_angle;
		return 0;
	}
	av_samples.push_back({ p_k, p_at, p_angle });
	if (av_samples.size() > 8) {
		av_samples.erase(av_samples.begin());
	}
	return result;
}

Vector3 CharacterRigNative::avatar_drawn_target(double p_drawn_tick, const Vector3 &p_target) {
	const size_t n = av_samples.size();
	av_drawn_angle = -1.0;
	if (n < 2) {
		return p_target;
	}
	if (p_drawn_tick <= av_samples[0].k) {
		return av_samples[0].spot;
	}
	for (size_t i = 1; i < n; i++) {
		if (p_drawn_tick <= av_samples[i].k) {
			if (av_samples[i - 1].angle >= 0.0 && av_samples[i].angle >= 0.0) {
				av_drawn_angle = av_samples[i].angle;
			}
			const double span = av_samples[i].k - av_samples[i - 1].k;
			const double t = span > 1e-9 ? (p_drawn_tick - av_samples[i - 1].k) / span : 0.0;
			return av_samples[i - 1].spot.lerp(av_samples[i].spot, (real_t)t);
		}
	}
	return av_samples[n - 1].spot;
}

Vector3 CharacterRigNative::avatar_along_line(const Vector3 &p_goal, double p_delta) {
	if (!p_goal.is_finite() || !std::isfinite(p_delta) || p_delta < 0.0) {
		return av_last_goal;
	}
	const double goal_dist = (double)p_goal.distance_to(av_last_goal);
	if (!av_smooth_set || !(goal_dist <= 2.0)) {
		av_offset = Vector3();
		av_last_goal = p_goal;
		av_smooth_set = true;
		return p_goal;
	}
	const Vector3 moved = p_goal - av_last_goal;
	av_last_goal = p_goal;
	if (av_drawn_angle >= 0.0) {
		const double rad = av_drawn_angle * kTau;
		const Vector3 heading((real_t)std::sin(rad), 0.0f, (real_t)(-std::cos(rad)));
		av_offset -= moved - heading * moved.dot(heading);
		av_offset -= heading * av_offset.dot(heading);
		av_offset *= (real_t)std::exp(-p_delta * kSideRate);
	} else {
		av_offset *= (real_t)std::exp(-p_delta * kFollowRate);
	}
	av_offset = limit_vec3_length(av_offset, kMaxOff);
	return p_goal + av_offset;
}

double CharacterRigNative::avatar_drawn_speed(double p_drawn_tick, const Vector3 &p_facing) const {
	const size_t n = av_samples.size();
	if (n < 2) {
		return 0.0;
	}
	for (size_t i = 1; i < n; i++) {
		if (p_drawn_tick <= av_samples[i].k) {
			if (p_drawn_tick < av_samples[i - 1].k) {
				return 0.0;
			}
			const double dt = av_samples[i].k - av_samples[i - 1].k;
			if (std::abs(dt) < 1e-9) {
				return 0.0;
			}
			const Vector3 step = av_samples[i].spot - av_samples[i - 1].spot;
			const double sgn = (double)step.dot(p_facing) < 0.0 ? -1.0 : 1.0;
			return (double)step.length() / dt * sgn;
		}
	}
	return 0.0;
}

double CharacterRigNative::avatar_body_yaw(bool p_firing, bool p_has_aim_target, const Vector3 &p_aim_target,
		const Vector3 &p_pos, double p_yaw_goal, bool p_walking) {
	if (!(p_firing && p_has_aim_target)) {
		return p_yaw_goal;
	}
	const Vector3 to = p_aim_target - p_pos;
	const double aim_yaw = std::atan2(-(double)to.x, -(double)to.z);
	if (!p_walking) {
		return aim_yaw;
	}
	if (std::abs(wrapf_d(aim_yaw - p_yaw_goal, -kPi, kPi)) > kMaxTwist + 0.35) {
		return p_yaw_goal + kPi;
	}
	return p_yaw_goal;
}

PackedFloat64Array CharacterRigNative::avatar_follow_step(const Vector3 &p_pos, double p_rot_y, double p_delta,
		double p_drawn_tick, const Vector3 &p_target, bool p_firing, bool p_has_aim_target,
		const Vector3 &p_aim_target, bool p_walking, double p_yaw_goal) {
	const double t = 1.0 - std::exp(-p_delta * kFollowRate);
	const Vector3 goal = avatar_along_line(avatar_drawn_target(p_drawn_tick, p_target), p_delta);
	const Vector3 new_pos = (av_samples.size() >= 2 && (double)p_pos.distance_to(goal) < 2.0)
			? goal
			: p_pos.lerp(goal, (real_t)t);
	const double body_yaw = avatar_body_yaw(p_firing, p_has_aim_target, p_aim_target, new_pos, p_yaw_goal, p_walking);
	const double new_rot_y = lerp_angle_d(p_rot_y, body_yaw, t);
	PackedFloat64Array out;
	out.resize(4);
	double *w = out.ptrw();
	w[0] = (double)new_pos.x;
	w[1] = (double)new_pos.y;
	w[2] = (double)new_pos.z;
	w[3] = new_rot_y;
	return out;
}

void CharacterRigNative::avatar_clear_line_yaw() {
	av_has_line_yaw = false;
}

double CharacterRigNative::avatar_facing_yaw(bool p_has_a, double p_a_val, int p_d_val, double p_k, bool p_walking) {
	if (p_has_a) {
		av_line_yaw = -p_a_val / 1000.0 * kTau;
		av_has_line_yaw = true;
		av_line_tick = p_k;
		return av_line_yaw;
	}
	const double d_yaw = -((double)p_d_val) / 16.0 * kTau;
	if (!av_has_line_yaw) {
		return d_yaw;
	}
	const bool stale = p_walking && p_k >= 0.0 && av_line_tick >= 0.0 && (p_k - av_line_tick) > kAngleHold;
	if (stale || std::abs(wrapf_d(d_yaw - av_line_yaw, -kPi, kPi)) > kPi / 4.0 + 0.01) {
		av_has_line_yaw = false;
		return d_yaw;
	}
	return av_line_yaw;
}

Vector3 CharacterRigNative::avatar_cap_lift(const Vector3 &p_v) {
	const double up = std::isnan((double)p_v.y) ? 0.0 : clamp_d((double)p_v.y, 0.0, kLiftMax);
	const double ax = std::isnan((double)p_v.x) ? 0.0 : clamp_d((double)p_v.x, -kOffsetMax, kOffsetMax);
	const double az = std::isnan((double)p_v.z) ? 0.0 : clamp_d((double)p_v.z, -kOffsetMax, kOffsetMax);
	const double len = std::hypot(ax, az);
	double rx = ax, rz = az;
	if (len > kOffsetMax && len > 1e-12) {
		const double s = kOffsetMax / len;
		rx *= s;
		rz *= s;
	}
	return Vector3((real_t)rx, (real_t)up, (real_t)rz);
}

Vector3 CharacterRigNative::avatar_own_frame(const Vector3 &p_v, double p_rot_y) {
	return p_v.rotated(Vector3(0.0f, 1.0f, 0.0f), (real_t)(-p_rot_y));
}

double CharacterRigNative::avatar_step_onto_ease(double p_stand, double p_goal, double p_delta) {
	if (p_stand == p_goal) {
		return p_stand;
	}
	const double rate = p_goal > p_stand ? kStepUpRate : kStepDownRate;
	double s = lerp_d(p_stand, p_goal, 1.0 - std::exp(-p_delta * rate));
	if (std::abs(s - p_goal) < 0.002) {
		s = p_goal;
	}
	return s;
}

double CharacterRigNative::avatar_aim_flashlight_yaw(const Vector3 &p_cam_ahead, double p_global_rot_y) {
	if (std::hypot((double)p_cam_ahead.x, (double)p_cam_ahead.z) > 0.01) {
		return wrapf_d(std::atan2(-(double)p_cam_ahead.x, -(double)p_cam_ahead.z) - p_global_rot_y, -kPi, kPi);
	}
	return 0.0;
}

Vector2 CharacterRigNative::avatar_beam_uv(const Vector3 &p_p) {
	const double p = kBeamPitch * kDegToRad;
	const Vector3 ax0(1.0f, 0.0f, 0.0f);
	const Vector3 ax1(0.0f, (real_t)std::cos(p), (real_t)(-std::sin(p)));
	const Vector3 ax2(0.0f, (real_t)(-std::sin(p)), (real_t)(-std::cos(p)));
	const Vector3 v = p_p - Vector3(0.0f, (real_t)kBeamHeight, 0.0f);
	const double along = (double)v.dot(ax2);
	if (along <= 0.001) {
		return Vector2(-1.0f, -1.0f);
	}
	const double t = std::tan(kBeamAngle * kDegToRad) * along;
	if (std::abs(t) < 1e-6) {
		return Vector2(-1.0f, -1.0f);
	}
	return Vector2((real_t)(0.5 + 0.5 * (double)v.dot(ax0) / t), (real_t)(0.5 - 0.5 * (double)v.dot(ax1) / t));
}

double CharacterRigNative::avatar_beam_spot_light(const Vector3 &p_p, const Vector3 &p_normal) {
	const Vector3 to = p_p - Vector3(0.0f, (real_t)kBeamHeight, 0.0f);
	const double d = (double)to.length();
	if (d < 0.001) {
		return 0.0;
	}
	const double p = kBeamPitch * kDegToRad;
	const Vector3 ax2(0.0f, (real_t)(-std::sin(p)), (real_t)(-std::cos(p)));
	const double q = d / kBeamRange;
	const double q4 = q * q * q * q;
	const double w1 = std::max(1.0 - q4, 0.0);
	const double window = w1 * w1;
	const double edge = std::cos(kBeamAngle * kDegToRad);
	const double scos = std::max((double)to.dot(ax2) / d, edge);
	const double rim = std::max(1e-4, (1.0 - scos) / std::max(1.0 - edge, 1e-6));
	const double ndotl = std::max(0.0, (double)p_normal.dot(-to / (real_t)d));
	return window * (1.0 - std::pow(rim, kBeamEdge)) * ndotl;
}

PackedByteArray CharacterRigNative::avatar_cone_picture_pixels(int p_side) {
	PackedByteArray data;
	if (p_side <= 0) {
		return data;
	}
	const int64_t side = std::min<int64_t>(p_side, 4096);
	if (data.resize(side * side * 2) != OK) {
		return PackedByteArray();
	}
	uint8_t *w = data.ptrw();
	const double px = (double)side / kConeTiles;
	for (int64_t y = 0; y < side; y++) {
		const double ahead = kConeAhead + kConeTiles * 0.5 - ((double)y + 0.5) / px;
		const double light = clamp_d(1.07 - 0.043 * ahead, 0.0, 1.0);
		const double half = 0.466 * (ahead - 0.2);
		for (int64_t x = 0; x < side; x++) {
			const double across = std::abs(((double)x + 0.5) / px - kConeTiles * 0.5);
			const uint8_t b = (half <= 0.0)
					? 0
					: (uint8_t)std::round(light * clamp_d((half - across) / 0.5 + 0.5, 0.0, 1.0) * 255.0);
			const int64_t idx = (y * side + x) * 2;
			w[idx] = b;
			w[idx + 1] = b;
		}
	}
	return data;
}

double CharacterRigNative::avatar_cone_at(const PackedByteArray &p_data, int p_side, double p_ahead, double p_across) {
	if (p_ahead < kBeamNearest || p_side <= 0 || p_data.size() < (int64_t)p_side * p_side * 2) {
		return 0.0;
	}
	const double px = (double)p_side / kConeTiles;
	const double u = (p_across + kConeTiles * 0.5) * px - 0.5;
	const double v = (kConeAhead + kConeTiles * 0.5 - p_ahead) * px - 0.5;
	const int x0 = (int)std::floor(u);
	const int y0 = (int)std::floor(v);
	if (x0 < -1 || y0 < -1 || x0 >= p_side || y0 >= p_side) {
		return 0.0;
	}
	const uint8_t *r = p_data.ptr();
	double a[4] = { 0.0, 0.0, 0.0, 0.0 };
	for (int k = 0; k < 4; k++) {
		const int x = x0 + (k & 1);
		const int y = y0 + (k >> 1);
		if (x >= 0 && y >= 0 && x < p_side && y < p_side) {
			a[k] = (double)r[(y * p_side + x) * 2 + 1] / 255.0;
		}
	}
	return lerp_d(lerp_d(a[0], a[1], u - x0), lerp_d(a[2], a[3], u - x0), v - y0);
}

Dictionary CharacterRigNative::avatar_beam_mask_pixels(const PackedByteArray &p_data, int p_side, int p_mask_size) const {
	Dictionary out;
	if (p_mask_size <= 0) {
		out[sn_data] = PackedByteArray();
		out[sn_gain] = 1.0;
		return out;
	}
	const int n = std::clamp(p_mask_size, 1, 2048);
	std::vector<float> ratio((size_t)n * n, 0.0f);
	const double pitch = kBeamPitch * kDegToRad;
	const Vector3 ax0(1.0f, 0.0f, 0.0f);
	const Vector3 ax1(0.0f, (real_t)std::cos(pitch), (real_t)(-std::sin(pitch)));
	const Vector3 ax2(0.0f, (real_t)(-std::sin(pitch)), (real_t)(-std::cos(pitch)));
	const double t = std::tan(kBeamAngle * kDegToRad);
	const Vector3 from(0.0f, (real_t)kBeamHeight, 0.0f);
	const Vector3 up_n(0.0f, 1.0f, 0.0f);
	double most = 0.0;
	for (int j = 0; j < n; j++) {
		const double up = (1.0 - 2.0 * ((double)j + 0.5) / (double)n) * t;
		for (int i = n >> 1; i < n; i++) {
			const Vector3 ray = ax0 * (real_t)((2.0 * ((double)i + 0.5) / (double)n - 1.0) * t) +
					ax1 * (real_t)up + ax2;
			if (ray.y > -0.001f) {
				continue;
			}
			const Vector3 ground = from + ray * (real_t)(kBeamHeight / -(double)ray.y);
			const double want = avatar_cone_at(p_data, p_side, -(double)ground.z, (double)ground.x);
			if (want <= 0.0) {
				continue;
			}
			const double own = avatar_beam_spot_light(ground, up_n);
			if (own < 0.001) {
				continue;
			}
			const double r = want / own;
			ratio[(size_t)j * n + (size_t)i] = (float)r;
			ratio[(size_t)j * n + (size_t)(n - 1 - i)] = (float)r;
			if (want > 0.05) {
				most = std::max(most, r);
			}
		}
	}
	most = std::max(most, 0.001);
	PackedByteArray rgb;
	rgb.resize((int64_t)n * n * 3);
	uint8_t *w = rgb.ptrw();
	for (int k = 0; k < n * n; k++) {
		const double lin = clamp_d((double)ratio[(size_t)k] / most, 0.0, 1.0);
		const double s = lin <= 0.0031308 ? (lin * 12.92) : (1.055 * std::pow(lin, 1.0 / 2.4) - 0.055);
		const uint8_t b = (uint8_t)std::round(s * 255.0);
		w[k * 3] = b;
		w[k * 3 + 1] = b;
		w[k * 3 + 2] = b;
	}
	out[sn_data] = rgb;
	out[sn_gain] = most;
	return out;
}

PackedFloat32Array CharacterRigNative::avatar_jets_compute(const Transform3D &p_global_xform, double p_lift, double p_burn,
		bool p_first_person, int64_t p_ticks_msec) const {
	PackedFloat32Array out;
	out.resize(12);
	float *w = out.ptrw();
	const Vector3 foot_r = pose_point(idx_shin_r, pose_tail_of(idx_shin_r));
	const Vector3 foot_l = pose_point(idx_shin_l, pose_tail_of(idx_shin_l));
	const Vector3 at_r = p_global_xform.xform(foot_r) + Vector3(0.0f, (real_t)p_lift, 0.0f);
	const Vector3 at_l = p_global_xform.xform(foot_l) + Vector3(0.0f, (real_t)p_lift, 0.0f);
	const double flick_r = 0.85 + 0.15 * std::sin((double)p_ticks_msec * 0.047);
	const double flick_l = 0.85 + 0.15 * std::sin((double)p_ticks_msec * 0.047 + 2.0);
	const double sr = p_burn * flick_r;
	const double sl = p_burn * flick_l;
	w[0] = (float)at_r.x;
	w[1] = (float)at_r.y;
	w[2] = (float)at_r.z;
	w[3] = (float)((double)at_r.y - 0.225 * sr);
	w[4] = (float)sr;
	w[5] = (float)at_l.x;
	w[6] = (float)at_l.y;
	w[7] = (float)at_l.z;
	w[8] = (float)((double)at_l.y - 0.225 * sl);
	w[9] = (float)sl;
	w[10] = p_burn > 0.05 ? 1.0f : 0.0f;
	w[11] = (p_burn > 0.05 && !p_first_person) ? 1.0f : 0.0f;
	return out;
}

// --- CameraRig GroundHeight & Follow/Clearance/Zoom ---

void CharacterRigNative::set_field(const Array &p_state) {
	gh_field = Field();
	gh_prev = Field();
	gh_on = false;
	if (p_state.size() < 11) {
		return;
	}
	if (!(bool)p_state[0]) {
		return;
	}
	auto take = [](Field &f, const Variant &p_data, const Variant &p_fmt, const Variant &p_orig,
						const Variant &p_step, const Variant &p_sz) {
		f.data = p_data;
		f.channels = channels_of((int64_t)p_fmt);
		const Vector2 o = p_orig;
		f.ox = (double)o.x;
		f.oz = (double)o.y;
		f.step = std::max((double)p_step, 1e-6);
		const Vector2i sz = p_sz;
		f.sx = sz.x;
		f.sz = sz.y;
		f.ok = f.sx > 0 && f.sz > 0 && f.data.size() >= f.sx * f.sz * f.channels * (int64_t)sizeof(float);
	};
	take(gh_field, p_state[1], p_state[2], p_state[3], p_state[4], p_state[5]);
	take(gh_prev, p_state[6], p_state[7], p_state[8], p_state[9], p_state[10]);
	gh_on = gh_field.ok;
}

double CharacterRigNative::sample_field_in(const Field &p_f, double p_x, double p_z) {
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

double CharacterRigNative::ground_at_internal(double p_x, double p_z) const {
	if (!gh_on || !gh_field.ok) {
		return 0.0;
	}
	double h = sample_field_in(gh_field, p_x, p_z);
	if (gh_mix < 1.0) {
		const double p = gh_prev.ok ? sample_field_in(gh_prev, p_x, p_z) : 0.0;
		h = lerp_d(p, h, gh_mix);
	}
	return h;
}

void CharacterRigNative::camera_reset_ground() {
	cam_ground_pitch = 0.0;
	cam_ground_back = 0.0;
}

void CharacterRigNative::camera_snap(const Vector3 &p_global_pos, bool p_focus_fix, bool p_in_cinematic) {
	if (p_focus_fix && !p_in_cinematic) {
		cam_last_goal = p_global_pos;
		cam_has_last_goal = true;
		cam_goal_y = (double)p_global_pos.y;
		cam_glide = Vector3();
	}
	cam_out_global_pos = p_global_pos;
}

void CharacterRigNative::camera_clear_zoom_shift() {
	cam_zoom_shift = Vector3();
	cam_zoom_shift_goal = Vector3();
	cam_has_zoom_from = false;
}

Dictionary CharacterRigNative::camera_zoom_toward(const Vector3 &p_global_pos, const Vector3 &p_ray_orig,
		const Vector3 &p_ray_dir, double p_before, double p_ratio, bool p_in_remote,
		double p_dist_now, double p_dist_goal, const Vector3 &p_target_pos) {
	Dictionary out;
	out[sn_has_hit] = false;
	if (std::abs(p_ratio - 1.0) < 1e-5) {
		return out;
	}
	const Plane plane(Vector3(0.0f, 1.0f, 0.0f), p_global_pos.y);
	Vector3 hit;
	if (!plane.intersects_ray(p_ray_orig, p_ray_dir, &hit)) {
		return out;
	}
	Vector3 off = (hit - p_global_pos) * (real_t)(p_before / std::max(p_dist_now, 0.001));
	off.y = 0.0f;
	off = limit_vec3_length(off, kCamZoomReachMax * p_before);
	const Vector3 move = off * (real_t)(1.0 - p_ratio);
	out[sn_has_hit] = true;
	out[sn_move] = move;
	if (p_in_remote) {
		cam_zoom_shift -= move;
		if (cam_has_last_goal) {
			cam_last_goal += move;
		}
		return out;
	}
	cam_zoom_shift_from = p_target_pos;
	cam_has_zoom_from = true;
	cam_zoom_shift_goal = limit_vec3_length(cam_zoom_shift_goal + move, kCamZoomShiftMax * p_dist_goal);
	return out;
}

bool CharacterRigNative::cam_clear_at(const Vector3 &p_global_pos, const Vector3 &p_body,
		double p_yaw, double p_dist, double p_pitch) const {
	const Basis turn = Basis(Vector3(0.0f, 1.0f, 0.0f), (real_t)(p_yaw * kDegToRad)) *
			Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)(-p_pitch * kDegToRad));
	const Vector3 eye = p_global_pos + turn.xform(Vector3(0.0f, 0.0f, (real_t)p_dist));
	if ((double)eye.y < ground_at_internal((double)eye.x, (double)eye.z) + kCamClearance) {
		return false;
	}
	static constexpr double kSamples[4] = { 0.2, 0.4, 0.6, 0.8 };
	for (double s : kSamples) {
		const Vector3 q = p_body.lerp(eye, (real_t)s);
		if ((double)q.y < ground_at_internal((double)q.x, (double)q.z) + kCamSightClearance) {
			return false;
		}
	}
	return true;
}

double CharacterRigNative::cam_pitch_needed(const Vector3 &p_global_pos, const Vector3 &p_body,
		double p_yaw, double p_dist, double p_pitch) const {
	double lo = p_pitch;
	if (cam_clear_at(p_global_pos, p_body, p_yaw, p_dist, lo)) {
		return 0.0;
	}
	double hi = lo;
	bool found = false;
	while (hi < kCamMaxPitch) {
		hi = std::min(hi + 5.0, kCamMaxPitch);
		if (cam_clear_at(p_global_pos, p_body, p_yaw, p_dist, hi)) {
			found = true;
			break;
		}
		lo = hi;
	}
	if (!found) {
		return std::max(kCamMaxPitch, p_pitch);
	}
	for (int i = 0; i < 7; i++) {
		const double mid = (lo + hi) * 0.5;
		if (cam_clear_at(p_global_pos, p_body, p_yaw, p_dist, mid)) {
			hi = mid;
		} else {
			lo = mid;
		}
	}
	return hi;
}

bool CharacterRigNative::cam_near_clear(const Vector3 &p_global_pos, double p_yaw, double p_pitch,
		double p_dist, double p_near, const Vector2 &p_vp_size, double p_back, bool p_ground_on) const {
	const Basis turn = Basis(Vector3(0.0f, 1.0f, 0.0f), (real_t)(p_yaw * kDegToRad)) *
			Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)(-p_pitch * kDegToRad));
	const double half_h = p_dist * kCamOrthoScale * 0.5;
	const double half_w = half_h * (double)p_vp_size.x / std::max((double)p_vp_size.y, 1.0);
	const Vector3 near_pt = p_global_pos + turn.xform(Vector3(0.0f, 0.0f, (real_t)(p_dist + p_back - p_near)));
	const Vector3 corners[4] = {
		Vector3((real_t)(-half_w), (real_t)(-half_h), 0.0f),
		Vector3(0.0f, (real_t)(-half_h), 0.0f),
		Vector3((real_t)half_w, (real_t)(-half_h), 0.0f),
		Vector3(0.0f, (real_t)half_h, 0.0f),
	};
	for (const Vector3 &c : corners) {
		const Vector3 q = near_pt + turn.xform(c);
		const double g = p_ground_on ? ground_at_internal((double)q.x, (double)q.z) : 0.0;
		if ((double)q.y < g + kCamSightClearance) {
			return false;
		}
	}
	return true;
}

double CharacterRigNative::cam_back_needed(const Vector3 &p_global_pos, double p_yaw, double p_pitch,
		double p_dist, double p_near, const Vector2 &p_vp_size, bool p_ground_on) const {
	if (!p_ground_on) {
		const double rad = p_pitch * kDegToRad;
		const double sin_p = std::sin(rad);
		const double cos_p = std::cos(rad);
		const double half_h = p_dist * kCamOrthoScale * 0.5;
		const double bottom_y = (double)p_global_pos.y + (p_dist - p_near) * sin_p - half_h * cos_p;
		if (bottom_y >= kCamSightClearance) {
			return 0.0;
		}
		return std::min((kCamSightClearance - bottom_y) / std::max(sin_p, 1e-4) + 0.001, 400.0);
	}
	if (cam_near_clear(p_global_pos, p_yaw, p_pitch, p_dist, p_near, p_vp_size, 0.0, true)) {
		return 0.0;
	}
	double lo = 0.0;
	double hi = 0.0;
	double step = 4.0;
	bool found = false;
	while (hi < 400.0) {
		hi = std::min(hi + step, 400.0);
		if (cam_near_clear(p_global_pos, p_yaw, p_pitch, p_dist, p_near, p_vp_size, hi, true)) {
			found = true;
			break;
		}
		lo = hi;
		step *= 1.5;
	}
	if (!found) {
		return hi;
	}
	for (int i = 0; i < 6; i++) {
		const double mid = (lo + hi) * 0.5;
		if (cam_near_clear(p_global_pos, p_yaw, p_pitch, p_dist, p_near, p_vp_size, mid, true)) {
			hi = mid;
		} else {
			lo = mid;
		}
	}
	return hi;
}

double CharacterRigNative::get_cam_shown_pitch() const {
	return std::max(cam_out_pitch, cam_ground_pitch);
}

void CharacterRigNative::camera_step(double p_delta, bool p_target_valid, const Vector3 &p_target_pos,
		const Vector3 &p_target_lifted, double p_view_lift, bool p_has_target_lift,
		bool p_in_cinematic, bool p_in_remote, bool p_first_person,
		bool p_ortho, bool p_remote_ortho, bool p_fp_ortho,
		bool p_focus_fix, bool p_follow_hills, bool p_ground_on, double p_ground_mix,
		double p_yaw_deg, double p_yaw_goal, double p_pitch_deg, double p_cine_pitch,
		double p_settle_pitch, bool p_has_settle_pitch, double p_dist, double p_dist_goal,
		double p_look_yaw, double p_look_pitch, const Vector2 &p_vp_size, double p_cam_near,
		bool p_mod_on, bool p_mod_shown, const Vector3 &p_mod_offset, const Vector3 &p_mod_turn,
		double p_mod_fov, bool p_vr_active, bool p_zoom_same_target, const Vector3 &p_global_pos) {
	gh_mix = p_ground_mix;
	const bool use_ortho = p_first_person ? p_fp_ortho : (p_in_remote ? p_remote_ortho : p_ortho);
	cam_out_use_ortho = use_ortho;
	cam_out_yaw = p_yaw_deg;
	cam_out_pitch = p_pitch_deg;
	cam_out_distance = p_dist;
	cam_out_settle_pitch = p_settle_pitch;
	cam_out_has_settle_pitch = p_has_settle_pitch;

	auto follow_pt = [&](const Vector3 &p) -> Vector3 {
		if (p_follow_hills) {
			return Vector3(p.x, (real_t)((double)p.y + ground_at_internal((double)p.x, (double)p.z)), p.z);
		}
		return Vector3(p.x, 0.0f, p.z);
	};

	auto focus_goal = [&]() -> Vector3 {
		Vector3 p = p_target_pos;
		if (!p_in_remote) {
			p += Vector3(p_target_lifted.x, 0.0f, p_target_lifted.z);
		}
		double y = (double)p.y + ground_at_internal((double)p.x, (double)p.z);
		if (!p_in_remote) {
			y += kCamBodyMid;
			if (p_has_target_lift) {
				y += p_view_lift;
			}
		}
		return Vector3(p.x, (real_t)y, p.z);
	};

	Vector3 cur_global = p_global_pos;
	if (p_first_person) {
		if (p_target_valid) {
			const Vector3 p = p_target_pos + p_target_lifted;
			cur_global = Vector3(p.x, (real_t)((double)p.y + ground_at_internal((double)p.x, (double)p.z)), p.z);
		}
		const Basis look = Basis(Vector3(0.0f, 1.0f, 0.0f), (real_t)(p_look_yaw * kDegToRad)) *
				Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)(-p_look_pitch * kDegToRad));
		cam_out_base_xform = Transform3D(look, Vector3(0.0f, (real_t)kCamEyeHeight, 0.0f));
		cam_out_ortho_size = 12.0;
	} else {
		// Ease zoom shift
		if (cam_zoom_shift != Vector3() || cam_zoom_shift_goal != Vector3()) {
			if (!p_zoom_same_target) {
				cam_zoom_shift = Vector3();
				cam_zoom_shift_goal = Vector3();
				cam_has_zoom_from = false;
			} else {
				if (p_in_remote) {
					cam_zoom_shift_goal = Vector3();
				} else if (p_target_valid && cam_has_zoom_from) {
					if (std::hypot((double)(p_target_pos.x - cam_zoom_shift_from.x),
								(double)(p_target_pos.z - cam_zoom_shift_from.z)) > kCamZoomShiftKeep) {
						cam_zoom_shift_goal = Vector3();
						cam_has_zoom_from = false;
					}
				}
				cam_zoom_shift = cam_zoom_shift.lerp(cam_zoom_shift_goal, (real_t)(1.0 - std::exp(-p_delta * 10.0)));
				if ((double)cam_zoom_shift.distance_to(cam_zoom_shift_goal) < 0.001) {
					cam_zoom_shift = cam_zoom_shift_goal;
				}
			}
		}

		// Follow target
		if (p_target_valid) {
			if (p_focus_fix && !p_in_cinematic) {
				const Vector3 goal = focus_goal();
				if (!cam_has_last_goal || (double)goal.distance_to(cam_last_goal) > kCamJump) {
					cam_glide = cur_global - goal;
					cam_goal_y = (double)goal.y;
				}
				cam_last_goal = goal;
				cam_has_last_goal = true;
				const double zoom_in = std::max(1.0, kCamDefaultDist / std::max(p_dist, 0.1));
				cam_goal_y = lerp_d(cam_goal_y, (double)goal.y, 1.0 - std::exp(-p_delta * kCamVerticalRate * zoom_in));
				cam_glide *= (real_t)std::exp(-p_delta * kCamFollowRate);
				if ((double)cam_glide.length() < 0.001) {
					cam_glide = Vector3();
				}
				cur_global = Vector3(goal.x, (real_t)cam_goal_y, goal.z) + cam_glide + cam_zoom_shift;
			} else {
				const Vector3 to = p_in_cinematic ? p_target_pos : (follow_pt(p_target_pos) + cam_zoom_shift);
				cur_global = cur_global.lerp(to, (real_t)(1.0 - std::exp(-p_delta * kCamFollowRate)));
				cam_has_last_goal = false;
			}
		}

		cam_out_yaw = lerp_d(p_yaw_deg, p_yaw_goal, 1.0 - std::exp(-p_delta * 10.0));
		const double rate = p_in_cinematic ? 1.6 : 10.0;
		cam_out_distance = lerp_d(p_dist, p_dist_goal, 1.0 - std::exp(-p_delta * rate));
		if (p_in_cinematic) {
			cam_out_pitch = lerp_d(p_pitch_deg, p_cine_pitch, 1.0 - std::exp(-p_delta * rate));
		} else if (p_has_settle_pitch) {
			cam_out_pitch = lerp_d(p_pitch_deg, p_settle_pitch, 1.0 - std::exp(-p_delta * 3.0));
			if (std::abs(cam_out_pitch - p_settle_pitch) < 0.05) {
				cam_out_pitch = p_settle_pitch;
				cam_out_has_settle_pitch = false;
			}
		}

		// Hold over ground
		double pitch_need = 0.0;
		double back_need = 0.0;
		if (p_focus_fix && !p_in_cinematic) {
			if (use_ortho) {
				back_need = cam_back_needed(cur_global, cam_out_yaw, cam_out_pitch, cam_out_distance, p_cam_near, p_vp_size, p_ground_on);
			} else if (p_ground_on) {
				const Vector3 body = p_target_valid ? focus_goal() : cur_global;
				pitch_need = cam_pitch_needed(cur_global, body, cam_out_yaw, cam_out_distance, cam_out_pitch);
			}
		}
		const double ease = 1.0 - std::exp(-p_delta * kCamLiftEase);
		if (use_ortho) {
			cam_ground_pitch = 0.0;
		} else if (pitch_need > cam_out_pitch) {
			cam_ground_pitch = std::max(pitch_need, lerp_d(std::max(cam_ground_pitch, cam_out_pitch), pitch_need, ease));
		} else if (cam_ground_pitch > cam_out_pitch + 0.05) {
			cam_ground_pitch = lerp_d(cam_ground_pitch, cam_out_pitch, ease);
		} else {
			cam_ground_pitch = 0.0;
		}
		cam_ground_back = std::max(back_need, lerp_d(cam_ground_back, back_need, ease));
		if (cam_ground_back < 0.01) {
			cam_ground_back = 0.0;
		}

		const double shown_pitch = std::max(cam_out_pitch, cam_ground_pitch);
		const Basis turn = Basis(Vector3(0.0f, 1.0f, 0.0f), (real_t)(cam_out_yaw * kDegToRad)) *
				Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)(-shown_pitch * kDegToRad));
		cam_out_base_xform = Transform3D(turn, turn.xform(Vector3(0.0f, 0.0f, (real_t)(cam_out_distance + cam_ground_back))));
		cam_out_ortho_size = cam_out_distance * kCamOrthoScale;
	}

	cam_out_global_pos = cur_global;
	cam_out_local_xform = cam_out_base_xform;
	const double own_fov = p_first_person ? kCamFirstPersonFov : 35.0;
	cam_out_fov = own_fov;
	cam_out_mod_shown = p_mod_shown;
	if (p_mod_on || p_mod_shown) {
		cam_out_mod_shown = p_mod_on && !p_in_cinematic && !p_in_remote && !p_vr_active;
		if (cam_out_mod_shown) {
			cam_out_local_xform.origin += cam_out_base_xform.basis.xform(p_mod_offset);
			cam_out_local_xform.basis = cam_out_base_xform.basis * Basis::from_euler(p_mod_turn);
			if (!use_ortho) {
				cam_out_fov = clamp_d(own_fov + p_mod_fov, 10.0, 120.0);
			}
		}
	}
}

Transform3D CharacterRigNative::camera_own_view(bool p_target_valid, const Vector3 &p_target_pos,
		const Vector3 &p_target_lifted, double p_view_lift, bool p_has_target_lift, bool p_in_remote,
		bool p_first_person, bool p_focus_fix, double p_look_yaw, double p_look_pitch, double p_yaw_goal,
		double p_pitch_deg, double p_dist_goal, const Vector3 &p_global_pos) const {
	Vector3 at = p_target_valid ? p_target_pos : p_global_pos;
	if (p_first_person) {
		const Basis look = Basis(Vector3(0.0f, 1.0f, 0.0f), (real_t)(p_look_yaw * kDegToRad)) *
				Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)(-p_look_pitch * kDegToRad));
		at += p_target_lifted;
		if (p_focus_fix) {
			at.y += (real_t)ground_at_internal((double)at.x, (double)at.z);
		}
		return Transform3D(look, at + Vector3(0.0f, (real_t)kCamEyeHeight, 0.0f));
	}
	if (!p_focus_fix) {
		const Basis flat = Basis(Vector3(0.0f, 1.0f, 0.0f), (real_t)(p_yaw_goal * kDegToRad)) *
				Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)(-p_pitch_deg * kDegToRad));
		return Transform3D(flat, at + flat.xform(Vector3(0.0f, 0.0f, (real_t)p_dist_goal)));
	}
	if (p_target_valid) {
		Vector3 p = p_target_pos;
		if (!p_in_remote) {
			p += Vector3(p_target_lifted.x, 0.0f, p_target_lifted.z);
		}
		double y = (double)p.y + ground_at_internal((double)p.x, (double)p.z);
		if (!p_in_remote) {
			y += kCamBodyMid;
			if (p_has_target_lift) {
				y += p_view_lift;
			}
		}
		at = Vector3(p.x, (real_t)y, p.z);
	}
	const Basis turn = Basis(Vector3(0.0f, 1.0f, 0.0f), (real_t)(p_yaw_goal * kDegToRad)) *
			Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)(-std::max(p_pitch_deg, cam_ground_pitch) * kDegToRad));
	return Transform3D(turn, at + turn.xform(Vector3(0.0f, 0.0f, (real_t)(p_dist_goal + cam_ground_back))));
}

Vector3 CharacterRigNative::camera_ground_forward(const Basis &p_basis) {
	Vector3 f = -p_basis.get_column(2);
	f.y = 0.0f;
	if ((double)f.length() < 0.01) {
		f = p_basis.get_column(1);
		f.y = 0.0f;
	}
	return f.normalized();
}

Vector3 CharacterRigNative::camera_ground_right(const Basis &p_basis) {
	Vector3 r = p_basis.get_column(0);
	r.y = 0.0f;
	return r.normalized();
}

double CharacterRigNative::camera_factorio_distance(double p_viewport_h) {
	const double tiles_high = p_viewport_h / kCamFactorioPxPerTile;
	const double size = tiles_high * std::sin(kCamFactorioPitch * kDegToRad);
	return size / kCamOrthoScale;
}

void CharacterRigNative::_bind_methods() {
	// CharacterPose
	ClassDB::bind_method(D_METHOD("pose_setup", "names", "parents", "heads", "tails"), &CharacterRigNative::pose_setup);
	ClassDB::bind_method(D_METHOD("pose_clear"), &CharacterRigNative::pose_clear);
	ClassDB::bind_method(D_METHOD("pose_add", "idx", "turn", "amount"), &CharacterRigNative::pose_add, DEFVAL(1.0));
	ClassDB::bind_method(D_METHOD("pose_add_name", "name", "turn", "amount"), &CharacterRigNative::pose_add_name, DEFVAL(1.0));
	ClassDB::bind_method(D_METHOD("pose_set_root", "root_offset", "body_turn", "body_pivot"), &CharacterRigNative::pose_set_root);
	ClassDB::bind_method(D_METHOD("pose_compute"), &CharacterRigNative::pose_compute);
	ClassDB::bind_method(D_METHOD("pose_rows"), &CharacterRigNative::pose_rows);
	ClassDB::bind_method(D_METHOD("pose_point", "idx", "rest"), &CharacterRigNative::pose_point);
	ClassDB::bind_method(D_METHOD("pose_frame", "idx", "rest"), &CharacterRigNative::pose_frame);
	ClassDB::bind_method(D_METHOD("pose_head_of", "idx"), &CharacterRigNative::pose_head_of);
	ClassDB::bind_method(D_METHOD("pose_tail_of", "idx"), &CharacterRigNative::pose_tail_of);
	ClassDB::bind_method(D_METHOD("pose_bone_index", "name"), &CharacterRigNative::pose_bone_index);
	ClassDB::bind_method(D_METHOD("pose_bone_count"), &CharacterRigNative::pose_bone_count);
	ClassDB::bind_method(D_METHOD("pose_turns"), &CharacterRigNative::pose_turns);
	ClassDB::bind_method(D_METHOD("pose_set_turns", "turns"), &CharacterRigNative::pose_set_turns);
	ClassDB::bind_method(D_METHOD("pose_skins"), &CharacterRigNative::pose_skins);

	// CharacterAnim
	ClassDB::bind_method(D_METHOD("set_anim_inputs", "running", "mining", "aiming", "firing", "aim_twist",
								 "dead", "mech", "extra_offset", "flying", "flight_height", "descending"),
			&CharacterRigNative::set_anim_inputs);
	ClassDB::bind_method(D_METHOD("set_pose_layer", "bones", "turns", "weights", "replace"), &CharacterRigNative::set_pose_layer);
	ClassDB::bind_method(D_METHOD("anim_kick", "strength"), &CharacterRigNative::anim_kick, DEFVAL(1.0));
	ClassDB::bind_method(D_METHOD("anim_step", "delta", "distance"), &CharacterRigNative::anim_step);
	ClassDB::bind_method(D_METHOD("get_pickaxe_shown"), &CharacterRigNative::get_pickaxe_shown);
	ClassDB::bind_method(D_METHOD("get_gun_shown"), &CharacterRigNative::get_gun_shown);
	ClassDB::bind_method(D_METHOD("get_footfalls"), &CharacterRigNative::get_footfalls);
	ClassDB::bind_method(D_METHOD("get_right_foot"), &CharacterRigNative::get_right_foot);
	ClassDB::bind_method(D_METHOD("get_mine_strike_hit"), &CharacterRigNative::get_mine_strike_hit);
	ClassDB::bind_method(D_METHOD("set_mine_strike_hit", "v"), &CharacterRigNative::set_mine_strike_hit);
	ClassDB::bind_method(D_METHOD("get_thrust"), &CharacterRigNative::get_thrust);
	ClassDB::bind_method(D_METHOD("get_air_state"), &CharacterRigNative::get_air_state);
	ClassDB::bind_method(D_METHOD("get_run_phase"), &CharacterRigNative::get_run_phase);
	ClassDB::bind_method(D_METHOD("set_run_phase", "v"), &CharacterRigNative::set_run_phase);
	ClassDB::bind_method(D_METHOD("get_fall"), &CharacterRigNative::get_fall);
	ClassDB::bind_method(D_METHOD("set_fall", "v"), &CharacterRigNative::set_fall);
	ClassDB::bind_method(D_METHOD("set_weights", "run", "mine", "aim", "ready"), &CharacterRigNative::set_weights);
	ClassDB::bind_method(D_METHOD("drawn_lift"), &CharacterRigNative::drawn_lift);
	ClassDB::bind_method(D_METHOD("air_weight"), &CharacterRigNative::air_weight);
	ClassDB::bind_method(D_METHOD("get_root_offset"), &CharacterRigNative::get_root_offset);
	ClassDB::bind_method(D_METHOD("get_body_turn"), &CharacterRigNative::get_body_turn);
	ClassDB::bind_method(D_METHOD("get_body_pivot"), &CharacterRigNative::get_body_pivot);
	ClassDB::bind_method(D_METHOD("get_w_run"), &CharacterRigNative::get_w_run);
	ClassDB::bind_method(D_METHOD("get_w_mine"), &CharacterRigNative::get_w_mine);
	ClassDB::bind_method(D_METHOD("get_w_aim"), &CharacterRigNative::get_w_aim);
	ClassDB::bind_method(D_METHOD("get_w_ready"), &CharacterRigNative::get_w_ready);
	ClassDB::bind_method(D_METHOD("get_speed"), &CharacterRigNative::get_speed);
	ClassDB::bind_method(D_METHOD("get_air_t"), &CharacterRigNative::get_air_t);
	ClassDB::bind_method(D_METHOD("get_duty"), &CharacterRigNative::get_duty);
	ClassDB::bind_method(D_METHOD("get_gait"), &CharacterRigNative::get_gait);
	ClassDB::bind_method(D_METHOD("set_gait", "v"), &CharacterRigNative::set_gait);
	ClassDB::bind_method(D_METHOD("get_loop_length"), &CharacterRigNative::get_loop_length);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("leg_ik", "l1", "l2", "x", "y"), &CharacterRigNative::leg_ik);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("hermite_curve", "keys", "s"), &CharacterRigNative::hermite_curve);

	// Avatar
	ClassDB::bind_method(D_METHOD("avatar_snap", "pos"), &CharacterRigNative::avatar_snap);
	ClassDB::bind_method(D_METHOD("avatar_sample", "k", "at", "angle"), &CharacterRigNative::avatar_sample);
	ClassDB::bind_method(D_METHOD("avatar_sample_count"), &CharacterRigNative::avatar_sample_count);
	ClassDB::bind_method(D_METHOD("avatar_drawn_target", "drawn_tick", "target"), &CharacterRigNative::avatar_drawn_target);
	ClassDB::bind_method(D_METHOD("avatar_along_line", "goal", "delta"), &CharacterRigNative::avatar_along_line);
	ClassDB::bind_method(D_METHOD("avatar_drawn_speed", "drawn_tick", "facing"), &CharacterRigNative::avatar_drawn_speed);
	ClassDB::bind_method(D_METHOD("avatar_follow_step", "pos", "rot_y", "delta", "drawn_tick", "target",
								 "firing", "has_aim_target", "aim_target", "walking", "yaw_goal"),
			&CharacterRigNative::avatar_follow_step);
	ClassDB::bind_method(D_METHOD("avatar_facing_yaw", "has_a", "a_val", "d_val", "k", "walking"),
			&CharacterRigNative::avatar_facing_yaw);
	ClassDB::bind_method(D_METHOD("avatar_clear_line_yaw"), &CharacterRigNative::avatar_clear_line_yaw);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("avatar_body_yaw", "firing", "has_aim_target", "aim_target", "pos", "yaw_goal", "walking"),
			&CharacterRigNative::avatar_body_yaw);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("avatar_cap_lift", "v"), &CharacterRigNative::avatar_cap_lift);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("avatar_own_frame", "v", "rot_y"), &CharacterRigNative::avatar_own_frame);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("avatar_step_onto_ease", "stand", "goal", "delta"), &CharacterRigNative::avatar_step_onto_ease);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("avatar_aim_flashlight_yaw", "cam_ahead", "global_rot_y"), &CharacterRigNative::avatar_aim_flashlight_yaw);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("avatar_beam_uv", "p"), &CharacterRigNative::avatar_beam_uv);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("avatar_beam_spot_light", "p", "normal"), &CharacterRigNative::avatar_beam_spot_light);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("avatar_cone_picture_pixels", "side"), &CharacterRigNative::avatar_cone_picture_pixels);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("avatar_cone_at", "data", "side", "ahead", "across"), &CharacterRigNative::avatar_cone_at);
	ClassDB::bind_method(D_METHOD("avatar_beam_mask_pixels", "data", "side", "mask_size"), &CharacterRigNative::avatar_beam_mask_pixels);
	ClassDB::bind_method(D_METHOD("avatar_jets_compute", "global_xform", "lift", "burn", "first_person", "ticks_msec"),
			&CharacterRigNative::avatar_jets_compute);

	// CameraRig
	ClassDB::bind_method(D_METHOD("set_field", "state"), &CharacterRigNative::set_field);
	ClassDB::bind_method(D_METHOD("set_field_mix", "mix"), &CharacterRigNative::set_field_mix);
	ClassDB::bind_method(D_METHOD("ground_at", "x", "z"), &CharacterRigNative::ground_at);
	ClassDB::bind_method(D_METHOD("camera_reset_ground"), &CharacterRigNative::camera_reset_ground);
	ClassDB::bind_method(D_METHOD("camera_snap", "global_pos", "focus_fix", "in_cinematic"), &CharacterRigNative::camera_snap);
	ClassDB::bind_method(D_METHOD("camera_clear_zoom_shift"), &CharacterRigNative::camera_clear_zoom_shift);
	ClassDB::bind_method(D_METHOD("camera_zoom_toward", "global_pos", "ray_orig", "ray_dir", "before", "ratio",
								 "in_remote", "dist_now", "dist_goal", "target_pos"),
			&CharacterRigNative::camera_zoom_toward);
	ClassDB::bind_method(D_METHOD("camera_step", "delta", "target_valid", "target_pos", "target_lifted", "view_lift",
								 "has_target_lift", "in_cinematic", "in_remote", "first_person", "ortho",
								 "remote_ortho", "fp_ortho", "focus_fix", "follow_hills", "ground_on",
								 "ground_mix", "yaw_deg", "yaw_goal", "pitch_deg", "cine_pitch",
								 "settle_pitch", "has_settle_pitch", "dist", "dist_goal", "look_yaw",
								 "look_pitch", "vp_size", "cam_near", "mod_on", "mod_shown", "mod_offset",
								 "mod_turn", "mod_fov", "vr_active", "zoom_same_target", "global_pos"),
			&CharacterRigNative::camera_step);
	ClassDB::bind_method(D_METHOD("get_cam_global_pos"), &CharacterRigNative::get_cam_global_pos);
	ClassDB::bind_method(D_METHOD("get_cam_local_xform"), &CharacterRigNative::get_cam_local_xform);
	ClassDB::bind_method(D_METHOD("get_cam_base_xform"), &CharacterRigNative::get_cam_base_xform);
	ClassDB::bind_method(D_METHOD("get_cam_yaw"), &CharacterRigNative::get_cam_yaw);
	ClassDB::bind_method(D_METHOD("get_cam_pitch"), &CharacterRigNative::get_cam_pitch);
	ClassDB::bind_method(D_METHOD("get_cam_distance"), &CharacterRigNative::get_cam_distance);
	ClassDB::bind_method(D_METHOD("get_cam_settle_pitch"), &CharacterRigNative::get_cam_settle_pitch);
	ClassDB::bind_method(D_METHOD("get_cam_has_settle_pitch"), &CharacterRigNative::get_cam_has_settle_pitch);
	ClassDB::bind_method(D_METHOD("get_cam_fov"), &CharacterRigNative::get_cam_fov);
	ClassDB::bind_method(D_METHOD("get_cam_ortho_size"), &CharacterRigNative::get_cam_ortho_size);
	ClassDB::bind_method(D_METHOD("get_cam_use_ortho"), &CharacterRigNative::get_cam_use_ortho);
	ClassDB::bind_method(D_METHOD("get_cam_mod_shown"), &CharacterRigNative::get_cam_mod_shown);
	ClassDB::bind_method(D_METHOD("get_cam_shown_pitch"), &CharacterRigNative::get_cam_shown_pitch);
	ClassDB::bind_method(D_METHOD("get_cam_zoom_shift"), &CharacterRigNative::get_cam_zoom_shift);
	ClassDB::bind_method(D_METHOD("get_cam_ground_pitch"), &CharacterRigNative::get_cam_ground_pitch);
	ClassDB::bind_method(D_METHOD("get_cam_ground_back"), &CharacterRigNative::get_cam_ground_back);
	ClassDB::bind_method(D_METHOD("camera_own_view", "target_valid", "target_pos", "target_lifted", "view_lift",
								 "has_target_lift", "in_remote", "first_person", "focus_fix", "look_yaw",
								 "look_pitch", "yaw_goal", "pitch_deg", "dist_goal", "global_pos"),
			&CharacterRigNative::camera_own_view);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("camera_ground_forward", "basis"), &CharacterRigNative::camera_ground_forward);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("camera_ground_right", "basis"), &CharacterRigNative::camera_ground_right);
	ClassDB::bind_static_method("CharacterRigNative", D_METHOD("camera_factorio_distance", "viewport_h"), &CharacterRigNative::camera_factorio_distance);
}
