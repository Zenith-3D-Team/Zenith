// SPDX-License-Identifier: GPL-3.0-or-later
#include "weapon_fx_native.h"
#include "sprite_fx_native.h"

#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/transform3d.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>

using namespace godot;

namespace {

constexpr float kPi = 3.14159265358979323846f;
constexpr float kTau = 6.28318530717958647692f;
constexpr float kTicks = 60.0f;

// WeaponFx constants
constexpr float kTracerLife = 0.075f;
constexpr float kTracerFade = 0.03f;
constexpr float kTracerWidth = 0.05f;
constexpr float kTracerWidthFar = 0.0045f;

constexpr float kMuzzleHeight = 1.1f;
constexpr float kFlyHeight = 0.8f;
constexpr float kArtilleryHeight = 9.0f;
constexpr float kThrowArc = 1.4f;

constexpr float kTrailNearSq = 55.0f * 55.0f;
constexpr float kTrailMidSq = 90.0f * 90.0f;
constexpr float kTrailFarSq = 140.0f * 140.0f;
constexpr float kTrailViewMargin = 6.0f;
constexpr float kStreamLightMergeSq = 9.0f;

// VehicleTracks constants
constexpr double kClockWrap = 10000.0;
constexpr float kTeleportDist = 6.0f;
constexpr double kStaleTimeout = 5.0;
constexpr float kTrackStride = 0.42f;
constexpr float kTankTrackX = 0.66f;
constexpr float kTankTrackW = 0.44f;
constexpr float kTankTrackL = 0.72f;
constexpr float kTankTrackLife = 14.0f;
constexpr float kCarTrackX = 0.74f;
constexpr float kCarTrackW = 0.24f;
constexpr float kCarTrackL = 0.60f;
constexpr float kCarTrackLife = 10.0f;
constexpr float kTankDirtStride = 0.26f;
constexpr float kCarDirtStride = 0.38f;
constexpr int kMaxStampsPerStep = 6;
constexpr int kMaxDirtStepsPerFrame = 4;

inline float clampf_val(float v, float lo, float hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline float lerpf_val(float a, float b, float t) {
	return a + (b - a) * t;
}

inline Color lerp_col(const Color &a, const Color &b, float t) {
	return Color(
			a.r + (b.r - a.r) * t,
			a.g + (b.g - a.g) * t,
			a.b + (b.b - a.b) * t,
			a.a + (b.a - a.a) * t);
}

inline float wrap_pi(float a) {
	return a - kTau * std::floor((a + kPi) / kTau);
}

inline int64_t pack_cell(int32_t cx, int32_t cy) {
	return (static_cast<int64_t>(cx) << 32) | static_cast<uint32_t>(cy);
}

inline int64_t pack_handle(int32_t slot, uint32_t gen) {
	return (static_cast<int64_t>(slot) << 32) | static_cast<int64_t>(gen);
}

inline uint32_t bump_gen(uint32_t g) {
	g += 1u;
	return g == 0u ? 1u : g;
}

inline void pack_mm20(float *dst, const Basis &b, const Vector3 &orig, const Color &col, const Color &cus) {
	dst[0] = b.rows[0][0];
	dst[1] = b.rows[0][1];
	dst[2] = b.rows[0][2];
	dst[3] = orig.x;
	dst[4] = b.rows[1][0];
	dst[5] = b.rows[1][1];
	dst[6] = b.rows[1][2];
	dst[7] = orig.y;
	dst[8] = b.rows[2][0];
	dst[9] = b.rows[2][1];
	dst[10] = b.rows[2][2];
	dst[11] = orig.z;
	dst[12] = col.r;
	dst[13] = col.g;
	dst[14] = col.b;
	dst[15] = col.a;
	dst[16] = cus.r;
	dst[17] = cus.g;
	dst[18] = cus.b;
	dst[19] = cus.a;
}

enum GroundKind {
	GK_OTHER = 0,
	GK_GRASS = 1,
	GK_MUD = 2,
	GK_PAVED = 3,
	GK_WATER = 4,
};

inline GroundKind classify_ground(const String &kind) {
	if (kind == "water") {
		return GK_WATER;
	}
	if (kind == "stone" || kind == "concrete" || kind == "metal") {
		return GK_PAVED;
	}
	if (kind == "grass") {
		return GK_GRASS;
	}
	if (kind == "mud") {
		return GK_MUD;
	}
	return GK_OTHER;
}

inline Color compute_rut_color(GroundKind gk, const Color &gc) {
	Color c(
			clampf_val(gc.r, 0.08f, 0.95f),
			clampf_val(gc.g, 0.08f, 0.95f),
			clampf_val(gc.b, 0.08f, 0.95f),
			1.0f);
	if (gk == GK_PAVED) {
		return lerp_col(c, Color(0.18f, 0.17f, 0.16f, 1.0f), 0.65f);
	}
	if (gk == GK_GRASS) {
		return lerp_col(c, Color(0.34f, 0.25f, 0.17f, 1.0f), 0.50f);
	}
	if (gk == GK_MUD) {
		return lerp_col(c, Color(0.24f, 0.19f, 0.14f, 1.0f), 0.45f);
	}
	return lerp_col(c, Color(0.32f, 0.24f, 0.17f, 1.0f), 0.22f);
}

inline Color compute_clod_color(GroundKind gk, const Color &gc, float wet) {
	Color c(
			clampf_val(gc.r, 0.10f, 0.92f),
			clampf_val(gc.g, 0.10f, 0.92f),
			clampf_val(gc.b, 0.10f, 0.92f),
			1.0f);
	if (gk == GK_GRASS) {
		c = lerp_col(c, Color(0.30f, 0.22f, 0.14f, 1.0f), 0.62f);
	} else if (gk == GK_MUD) {
		c = lerp_col(c, Color(0.22f, 0.17f, 0.12f, 1.0f), 0.50f);
	} else {
		c = lerp_col(c, Color(0.28f, 0.22f, 0.16f, 1.0f), 0.24f);
	}
	if (wet > 0.3f) {
		c = lerp_col(c, Color(0.16f, 0.12f, 0.09f, 1.0f), clampf_val((wet - 0.3f) * 0.78f, 0.0f, 0.52f));
	}
	return c;
}

} // namespace

WeaponFxNative::WeaponFxNative() {
	tracer_buf_.resize(MAX_TRACERS * TRACER_STRIDE);
	track_buf_.resize(MAX_TRACKS * TRACK_STRIDE);
	dirt_buf_.resize(MAX_DIRT * TRACK_STRIDE);
}

inline float WeaponFxNative::randf_unit() {
	uint32_t x = rng_state_;
	x ^= x << 13;
	x ^= x >> 17;
	x ^= x << 5;
	rng_state_ = x;
	return static_cast<float>(x & 0x00FFFFFFu) * (1.0f / 16777216.0f);
}

inline float WeaponFxNative::randf_range(float lo, float hi) {
	return lo + (hi - lo) * randf_unit();
}

// --- Spatial dedup -------------------------------------------------------------------------------

uint32_t WeaponFxNative::intern_dedup_name(const String &p_name) {
	CharString cs = p_name.utf8();
	std::string key(cs.get_data(), static_cast<size_t>(cs.length()));
	auto it = dedup_names_.find(key);
	if (it != dedup_names_.end()) {
		return it->second;
	}
	uint32_t id = static_cast<uint32_t>(dedup_names_.size()) + 1u;
	dedup_names_.emplace(std::move(key), id);
	return id;
}

void WeaponFxNative::dedup_record(const String &p_name, float p_x, float p_z, int64_t p_now_msec, float p_range) {
	const float inv_r = p_range > 0.001f ? (1.0f / p_range) : 1.0f;
	const int32_t cx = static_cast<int32_t>(std::floor(p_x * inv_r));
	const int32_t cy = static_cast<int32_t>(std::floor(p_z * inv_r));
	DedupEntry e;
	e.name_id = intern_dedup_name(p_name);
	e.x = p_x;
	e.z = p_z;
	e.msec = p_now_msec;
	e.cx = cx;
	e.cy = cy;
	e.alive = true;
	const size_t idx = dedup_entries_.size();
	dedup_entries_.push_back(e);
	dedup_cells_[pack_cell(cx, cy)].push_back(idx);
	dedup_active_ += 1;
}

bool WeaponFxNative::dedup_has(const String &p_name, float p_x, float p_z, int64_t p_cutoff_msec, float p_range) {
	if (dedup_active_ <= 0) {
		return false;
	}
	const uint32_t nid = intern_dedup_name(p_name);
	const float range_sq = p_range * p_range;
	if (dedup_active_ <= 8) {
		for (size_t i = dedup_head_; i < dedup_entries_.size(); ++i) {
			const DedupEntry &e = dedup_entries_[i];
			if (!e.alive) {
				continue;
			}
			if (e.name_id == nid && e.msec > p_cutoff_msec) {
				const float dx = e.x - p_x;
				const float dz = e.z - p_z;
				if (dx * dx + dz * dz < range_sq) {
					return true;
				}
			}
		}
		return false;
	}
	const float inv_r = p_range > 0.001f ? (1.0f / p_range) : 1.0f;
	const int32_t cx = static_cast<int32_t>(std::floor(p_x * inv_r));
	const int32_t cy = static_cast<int32_t>(std::floor(p_z * inv_r));
	for (int32_t dy = -1; dy <= 1; ++dy) {
		for (int32_t dx = -1; dx <= 1; ++dx) {
			const int64_t key = pack_cell(cx + dx, cy + dy);
			auto it = dedup_cells_.find(key);
			if (it == dedup_cells_.end()) {
				continue;
			}
			std::vector<size_t> &arr = it->second;
			for (size_t k = arr.size(); k > 0; --k) {
				const size_t idx = arr[k - 1];
				DedupEntry &e = dedup_entries_[idx];
				if (!e.alive || e.msec <= p_cutoff_msec) {
					if (e.alive) {
						e.alive = false;
						dedup_active_ -= 1;
					}
					arr[k - 1] = arr.back();
					arr.pop_back();
					continue;
				}
				if (e.name_id == nid) {
					const float ddx = e.x - p_x;
					const float ddz = e.z - p_z;
					if (ddx * ddx + ddz * ddz < range_sq) {
						return true;
					}
				}
			}
			if (arr.empty()) {
				dedup_cells_.erase(it);
			}
		}
	}
	return false;
}

int WeaponFxNative::dedup_prune(int64_t p_cutoff_msec) {
	int pruned_front = 0;
	while (dedup_head_ < dedup_entries_.size()) {
		DedupEntry &e = dedup_entries_[dedup_head_];
		if (e.msec > p_cutoff_msec && e.alive) {
			break;
		}
		if (e.alive) {
			e.alive = false;
			dedup_active_ -= 1;
			const int64_t key = pack_cell(e.cx, e.cy);
			auto it = dedup_cells_.find(key);
			if (it != dedup_cells_.end()) {
				std::vector<size_t> &arr = it->second;
				for (size_t i = 0; i < arr.size(); ++i) {
					if (arr[i] == dedup_head_) {
						arr[i] = arr.back();
						arr.pop_back();
						break;
					}
				}
				if (arr.empty()) {
					dedup_cells_.erase(it);
				}
			}
		}
		dedup_head_ += 1;
		pruned_front += 1;
	}
	if (dedup_head_ >= dedup_entries_.size()) {
		dedup_entries_.clear();
		dedup_cells_.clear();
		dedup_head_ = 0;
		dedup_active_ = 0;
	} else if (dedup_head_ > 256) {
		const size_t shift = dedup_head_;
		dedup_entries_.erase(dedup_entries_.begin(), dedup_entries_.begin() + static_cast<ptrdiff_t>(shift));
		dedup_head_ = 0;
		for (auto &kv : dedup_cells_) {
			for (size_t &idx : kv.second) {
				idx -= shift;
			}
		}
	}
	return pruned_front;
}

void WeaponFxNative::dedup_clear() {
	dedup_entries_.clear();
	dedup_cells_.clear();
	dedup_head_ = 0;
	dedup_active_ = 0;
}

// --- Tracers -------------------------------------------------------------------------------------

void WeaponFxNative::tracer_add(const Vector3 &p_a, const Vector3 &p_b, const Color &p_col, bool p_fx_opt) {
	Tracer t;
	t.ax = p_a.x;
	t.ay = p_a.y;
	t.az = p_a.z;
	t.bx = p_b.x;
	t.by = p_b.y;
	t.bz = p_b.z;
	t.age = 0.0f;
	t.r = p_col.r;
	t.g = p_col.g;
	t.b = p_col.b;
	if (static_cast<int>(tracers_.size()) >= MAX_TRACERS) {
		if (p_fx_opt) {
			if (tracer_cursor_ >= static_cast<int>(tracers_.size())) {
				tracer_cursor_ = 0;
			}
			tracers_[static_cast<size_t>(tracer_cursor_)] = t;
			tracer_cursor_ = (tracer_cursor_ + 1) % MAX_TRACERS;
		} else {
			tracers_.erase(tracers_.begin());
			tracers_.push_back(t);
		}
	} else {
		tracers_.push_back(t);
	}
}

int WeaponFxNative::tracer_step(float p_delta, const Vector3 &p_cam_pos, bool p_has_cam, const RID &p_mm_rid) {
	if (tracers_.empty()) {
		return 0;
	}
	const float step = std::min(p_delta, 1.0f / 30.0f);
	const float life_total = kTracerLife + kTracerFade;
	const int64_t need = static_cast<int64_t>(MAX_TRACERS) * TRACER_STRIDE;
	if (tracer_buf_.size() != need) {
		tracer_buf_.resize(need);
	}
	float *buf = tracer_buf_.ptrw();

	int n = 0;
	size_t i = 0;
	size_t count = tracers_.size();
	while (i < count) {
		Tracer &t = tracers_[i];
		t.age += step;
		if (t.age >= life_total) {
			count -= 1;
			if (i < count) {
				tracers_[i] = tracers_[count];
			}
			tracers_.pop_back();
			continue;
		}
		i += 1;
		if (!p_has_cam) {
			continue;
		}
		const Vector3 a(t.ax, t.ay, t.az);
		const Vector3 b(t.bx, t.by, t.bz);
		const Vector3 span = b - a;
		const float dist = span.length();
		if (dist <= 0.0001f) {
			continue;
		}
		const float tail_len = std::min(dist * 0.33f, 4.0f);
		const float head_k = std::min(t.age / kTracerLife, 1.0f);
		const Vector3 head = a + span * head_k;
		float tail_d = std::max(dist * head_k - tail_len, 0.0f);
		if (t.age > kTracerLife) {
			tail_d = lerpf_val(tail_d, dist, (t.age - kTracerLife) / kTracerFade);
		}
		const Vector3 tail = a + span * (tail_d / dist);
		const Vector3 along = head - tail;
		const float length = along.length();
		if (length < 0.02f) {
			continue;
		}
		const Vector3 mid = (head + tail) * 0.5f;
		const Vector3 x = along / length;
		const Vector3 view = p_cam_pos - mid;
		Vector3 y = x.cross(view);
		const float y_len_sq = y.length_squared();
		if (y_len_sq < 0.001f) {
			y = Vector3(0.0f, 1.0f, 0.0f);
		} else {
			y /= std::sqrt(y_len_sq);
		}
		Vector3 z = x.cross(y);
		const float z_len_sq = z.length_squared();
		if (z_len_sq > 1e-8f) {
			z /= std::sqrt(z_len_sq);
		}
		const float width = kTracerWidth + kTracerWidthFar * view.length();
		const Vector3 bx_v = x * length;
		const Vector3 by_v = y * width;

		float *dst = buf + static_cast<int64_t>(n) * TRACER_STRIDE;
		dst[0] = bx_v.x;
		dst[1] = by_v.x;
		dst[2] = z.x;
		dst[3] = mid.x;
		dst[4] = bx_v.y;
		dst[5] = by_v.y;
		dst[6] = z.y;
		dst[7] = mid.y;
		dst[8] = bx_v.z;
		dst[9] = by_v.z;
		dst[10] = z.z;
		dst[11] = mid.z;
		dst[12] = t.r;
		dst[13] = t.g;
		dst[14] = t.b;
		dst[15] = 1.0f;
		n += 1;
	}
	if (n > 0 && p_mm_rid.is_valid()) {
		RenderingServer::get_singleton()->multimesh_set_buffer(p_mm_rid, tracer_buf_);
	}
	return n;
}

void WeaponFxNative::tracer_clear() {
	tracers_.clear();
	tracer_cursor_ = 0;
}

// --- Flyers --------------------------------------------------------------------------------------

WeaponFxNative::FlyerSlot *WeaponFxNative::resolve_flyer(int64_t p_handle) {
	if (p_handle < 0) {
		return nullptr;
	}
	const int32_t slot = static_cast<int32_t>(p_handle >> 32);
	const uint32_t gen = static_cast<uint32_t>(p_handle & 0xFFFFFFFFLL);
	if (slot < 0 || slot >= static_cast<int32_t>(flyer_slots_.size()) || gen == 0u) {
		return nullptr;
	}
	FlyerSlot &f = flyer_slots_[static_cast<size_t>(slot)];
	if (f.active_pos < 0 || f.gen != gen) {
		return nullptr;
	}
	return &f;
}

int64_t WeaponFxNative::flyer_add(int p_user_id, int p_kind, float p_px, float p_pz,
		float p_first_x, float p_first_z, int64_t p_at_msec, bool p_near_shooter, float p_landing,
		const PackedInt32Array &p_card_pools, const PackedInt64Array &p_card_handles,
		int p_shadow_pool, int64_t p_shadow_handle, const PackedFloat32Array &p_smk_rates) {
	int32_t slot = -1;
	if (!flyer_free_.empty()) {
		slot = flyer_free_.back();
		flyer_free_.pop_back();
	} else {
		slot = static_cast<int32_t>(flyer_slots_.size());
		flyer_slots_.emplace_back();
	}
	FlyerSlot &f = flyer_slots_[static_cast<size_t>(slot)];
	f.gen = bump_gen(f.gen);
	f.active_pos = static_cast<int32_t>(flyer_active_.size());
	flyer_active_.push_back(slot);

	f.user_id = p_user_id;
	f.kind = p_kind;
	f.px = p_px;
	f.pz = p_pz;
	f.vx = 0.0f;
	f.vz = 0.0f;
	f.first_x = p_first_x;
	f.first_z = p_first_z;
	f.at_msec = p_at_msec;
	f.near_shooter = p_near_shooter;
	f.landing = p_landing;
	f.shadow_pool = p_shadow_pool;
	f.shadow_handle = p_shadow_handle;

	const int64_t cn = std::min(p_card_pools.size(), p_card_handles.size());
	f.cards.resize(static_cast<size_t>(cn));
	for (int64_t i = 0; i < cn; ++i) {
		f.cards[static_cast<size_t>(i)] = FlyerCard{p_card_pools[i], p_card_handles[i]};
	}
	const int64_t sn = p_smk_rates.size();
	f.smk.resize(static_cast<size_t>(sn));
	for (int64_t i = 0; i < sn; ++i) {
		f.smk[static_cast<size_t>(i)] = FlyerSmk{p_smk_rates[i], 0.0f};
	}
	return pack_handle(slot, f.gen);
}

void WeaponFxNative::flyer_update(int64_t p_handle, float p_px, float p_pz, float p_vx, float p_vz, int64_t p_at_msec) {
	FlyerSlot *f = resolve_flyer(p_handle);
	if (f == nullptr) {
		return;
	}
	f->px = p_px;
	f->pz = p_pz;
	f->vx = p_vx;
	f->vz = p_vz;
	f->at_msec = p_at_msec;
}

void WeaponFxNative::flyer_remove(int64_t p_handle) {
	FlyerSlot *f = resolve_flyer(p_handle);
	if (f == nullptr) {
		return;
	}
	const int32_t slot = static_cast<int32_t>(p_handle >> 32);
	const int32_t ap = f->active_pos;
	const int32_t last_slot = flyer_active_.back();
	flyer_active_[static_cast<size_t>(ap)] = last_slot;
	flyer_slots_[static_cast<size_t>(last_slot)].active_pos = ap;
	flyer_active_.pop_back();
	f->active_pos = -1;
	f->gen = bump_gen(f->gen);
	f->cards.clear();
	f->smk.clear();
	flyer_free_.push_back(slot);
}

void WeaponFxNative::flyer_clear() {
	flyer_slots_.clear();
	flyer_active_.clear();
	flyer_free_.clear();
	flyer_smoke_ids_.resize(0);
	flyer_smoke_vecs_.resize(0);
}

int WeaponFxNative::step_flyers(float p_delta, int64_t p_now_msec, bool p_has_cam,
		const Vector3 &p_cam_pos, const Vector3 &p_cam_bx, const Vector3 &p_cam_by,
		const PackedFloat32Array &p_cam_planes_abcd, float p_lift_margin,
		bool p_has_avatar, const Vector3 &p_avatar_pos, bool p_fx_opt, Object *p_sprite_fx_nat) {
	flyer_smoke_ids_.resize(0);
	flyer_smoke_vecs_.resize(0);
	if (flyer_active_.empty()) {
		return 0;
	}
	SpriteFxNative *sfx_nat = Object::cast_to<SpriteFxNative>(p_sprite_fx_nat);
	const int plane_n = static_cast<int>(p_cam_planes_abcd.size() / 4);
	const float *planes = plane_n > 0 ? p_cam_planes_abcd.ptr() : nullptr;
	const float plane_margin = kTrailViewMargin + p_lift_margin;
	const bool check_planes = p_has_cam && plane_n > 0;

	int smoke_events = 0;
	for (int32_t slot : flyer_active_) {
		FlyerSlot &f = flyer_slots_[static_cast<size_t>(slot)];
		const float ahead = clampf_val(static_cast<float>(p_now_msec - f.at_msec) * 0.001f, 0.0f, 0.1f);
		const float vx = f.vx;
		const float vz = f.vz;
		const float ax = f.px + vx * ahead;
		const float az = f.pz + vz * ahead;
		const float dx = ax - f.first_x;
		const float dz = az - f.first_z;
		const float d = std::sqrt(dx * dx + dz * dz);

		float h = kFlyHeight;
		if (f.kind == 2) {
			h = 1.5f + kArtilleryHeight * clampf_val(d / 12.0f, 0.0f, 1.0f);
		} else if (f.kind == 3) {
			const float l = f.landing > 0.5f ? f.landing : 10.0f;
			const float p = clampf_val(d / l, 0.0f, 1.0f);
			h = lerpf_val(kMuzzleHeight, 0.25f, p) + kThrowArc * 4.0f * p * (1.0f - p);
		} else if (f.near_shooter) {
			h = lerpf_val(kMuzzleHeight, kFlyHeight, clampf_val(d / 8.0f, 0.0f, 1.0f));
		}

		const Vector3 p3(ax, h, az);
		const float vel_sq = vx * vx + vz * vz;
		if (sfx_nat != nullptr) {
			if (f.kind == 0 && vel_sq > 0.0001f && p_has_cam) {
				const float sx = vx * p_cam_bx.x + vz * p_cam_bx.z;
				const float sy = vx * p_cam_by.x + vz * p_cam_by.z;
				const float spin = std::atan2(-sx, sy);
				for (const FlyerCard &c : f.cards) {
					sfx_nat->set_v3(c.pool_id, c.handle, SpriteFxNative::VEC_POS, p3);
					sfx_nat->set_f(c.pool_id, c.handle, SpriteFxNative::FIELD_SPIN, spin);
				}
			} else {
				for (const FlyerCard &c : f.cards) {
					sfx_nat->set_v3(c.pool_id, c.handle, SpriteFxNative::VEC_POS, p3);
				}
			}
			if (f.shadow_handle >= 0) {
				sfx_nat->set_v3(f.shadow_pool, f.shadow_handle, SpriteFxNative::VEC_POS, Vector3(ax, 0.02f, az));
			}
		}

		if (!f.smk.empty()) {
			float trail_scale = 1.0f;
			if (p_fx_opt) {
				if (check_planes) {
					bool culled = false;
					for (int pi = 0; pi < plane_n; ++pi) {
						const float *pl = planes + pi * 4;
						// Plane equation in Godot: normal.dot(p) - d > margin
						const float dist = pl[0] * p3.x + pl[1] * p3.y + pl[2] * p3.z - pl[3];
						if (dist > plane_margin) {
							culled = true;
							break;
						}
					}
					if (culled) {
						trail_scale = 0.0f;
					} else {
						const float cx = p3.x - p_cam_pos.x;
						const float cy = p3.y - p_cam_pos.y;
						const float cz = p3.z - p_cam_pos.z;
						const float d_sq = cx * cx + cy * cy + cz * cz;
						if (d_sq <= kTrailNearSq) {
							trail_scale = 1.0f;
						} else if (d_sq <= kTrailMidSq) {
							trail_scale = 0.5f;
						} else if (d_sq <= kTrailFarSq) {
							trail_scale = 0.25f;
						} else {
							trail_scale = 0.0f;
						}
					}
				} else if (p_has_avatar) {
					const float cx = p3.x - p_avatar_pos.x;
					const float cy = p3.y - p_avatar_pos.y;
					const float cz = p3.z - p_avatar_pos.z;
					const float d_sq = cx * cx + cy * cy + cz * cz;
					if (d_sq <= kTrailNearSq) {
						trail_scale = 1.0f;
					} else if (d_sq <= kTrailMidSq) {
						trail_scale = 0.5f;
					} else if (d_sq <= kTrailFarSq) {
						trail_scale = 0.25f;
					} else {
						trail_scale = 0.0f;
					}
				}
			}

			if (trail_scale <= 0.0f) {
				for (FlyerSmk &s : f.smk) {
					s.due = 0.0f;
				}
				continue;
			}

			const float inv_v = vel_sq > 0.0001f ? (-0.3f / std::sqrt(vel_sq)) : 0.0f;
			const float back_x = vx * inv_v;
			const float back_z = vz * inv_v;
			// GDScript shares one f.smoke_due across f.smk entries; match that exact accumulation
			float shared_due = f.smk[0].due;
			for (size_t si = 0; si < f.smk.size(); ++si) {
				shared_due += f.smk[si].rate * p_delta * kTicks * trail_scale;
				int emit_n = 0;
				while (shared_due >= 1.0f) {
					shared_due -= 1.0f;
					emit_n += 1;
				}
				if (emit_n > 0) {
					const int64_t id_off = static_cast<int64_t>(smoke_events) * 3;
					const int64_t v_off = static_cast<int64_t>(smoke_events) * 5;
					flyer_smoke_ids_.resize(id_off + 3);
					flyer_smoke_vecs_.resize(v_off + 5);
					flyer_smoke_ids_.set(id_off + 0, f.user_id);
					flyer_smoke_ids_.set(id_off + 1, static_cast<int32_t>(si));
					flyer_smoke_ids_.set(id_off + 2, emit_n);
					flyer_smoke_vecs_.set(v_off + 0, p3.x);
					flyer_smoke_vecs_.set(v_off + 1, p3.y);
					flyer_smoke_vecs_.set(v_off + 2, p3.z);
					flyer_smoke_vecs_.set(v_off + 3, back_x);
					flyer_smoke_vecs_.set(v_off + 4, back_z);
					smoke_events += 1;
				}
			}
			f.smk[0].due = std::min(shared_due, 4.0f);
		}
	}
	return smoke_events;
}

// --- Streams -------------------------------------------------------------------------------------

WeaponFxNative::StreamSlot *WeaponFxNative::resolve_stream(int64_t p_handle) {
	if (p_handle < 0) {
		return nullptr;
	}
	const int32_t slot = static_cast<int32_t>(p_handle >> 32);
	const uint32_t gen = static_cast<uint32_t>(p_handle & 0xFFFFFFFFLL);
	if (slot < 0 || slot >= static_cast<int32_t>(stream_slots_.size()) || gen == 0u) {
		return nullptr;
	}
	StreamSlot &st = stream_slots_[static_cast<size_t>(slot)];
	if (st.active_pos < 0 || st.gen != gen) {
		return nullptr;
	}
	return &st;
}

const WeaponFxNative::StreamSlot *WeaponFxNative::resolve_stream_const(int64_t p_handle) const {
	if (p_handle < 0) {
		return nullptr;
	}
	const int32_t slot = static_cast<int32_t>(p_handle >> 32);
	const uint32_t gen = static_cast<uint32_t>(p_handle & 0xFFFFFFFFLL);
	if (slot < 0 || slot >= static_cast<int32_t>(stream_slots_.size()) || gen == 0u) {
		return nullptr;
	}
	const StreamSlot &st = stream_slots_[static_cast<size_t>(slot)];
	if (st.active_pos < 0 || st.gen != gen) {
		return nullptr;
	}
	return &st;
}

int64_t WeaponFxNative::stream_add(float p_ss, float p_sa, float p_width, const Color &p_tint) {
	int32_t slot = -1;
	if (!stream_free_.empty()) {
		slot = stream_free_.back();
		stream_free_.pop_back();
	} else {
		slot = static_cast<int32_t>(stream_slots_.size());
		stream_slots_.emplace_back();
	}
	StreamSlot &st = stream_slots_[static_cast<size_t>(slot)];
	st.gen = bump_gen(st.gen);
	st.active_pos = static_cast<int32_t>(stream_active_.size());
	stream_active_.push_back(slot);
	st.ss = p_ss;
	st.sa = p_sa;
	st.width = p_width;
	st.r = p_tint.r;
	st.g = p_tint.g;
	st.b = p_tint.b;
	st.alpha = p_tint.a;
	st.particles.clear();
	return pack_handle(slot, st.gen);
}

void WeaponFxNative::stream_set_style(int64_t p_handle, float p_ss, float p_sa, float p_width, const Color &p_tint) {
	StreamSlot *st = resolve_stream(p_handle);
	if (st == nullptr) {
		return;
	}
	st->ss = p_ss;
	st->sa = p_sa;
	st->width = p_width;
	st->r = p_tint.r;
	st->g = p_tint.g;
	st->b = p_tint.b;
	st->alpha = p_tint.a;
}

void WeaponFxNative::stream_add_particle(int64_t p_handle, int p_pool_id, int64_t p_card_handle, float p_dur,
		const Vector3 &p_from, const Vector3 &p_to, float p_arc_top) {
	StreamSlot *st = resolve_stream(p_handle);
	if (st == nullptr) {
		return;
	}
	StreamParticle sp;
	sp.pool_id = p_pool_id;
	sp.handle = p_card_handle;
	sp.age = 0.0f;
	sp.dur = std::max(p_dur, 0.001f);
	sp.ax = p_from.x;
	sp.ay = p_from.y;
	sp.az = p_from.z;
	sp.bx = p_to.x;
	sp.by = p_to.y;
	sp.bz = p_to.z;
	sp.arc_top = p_arc_top;
	st->particles.push_back(sp);
}

void WeaponFxNative::stream_remove(int64_t p_handle, Object *p_sprite_fx_nat) {
	StreamSlot *st = resolve_stream(p_handle);
	if (st == nullptr) {
		return;
	}
	SpriteFxNative *sfx_nat = Object::cast_to<SpriteFxNative>(p_sprite_fx_nat);
	if (sfx_nat != nullptr) {
		for (const StreamParticle &sp : st->particles) {
			sfx_nat->kill(sp.pool_id, sp.handle);
		}
	}
	const int32_t slot = static_cast<int32_t>(p_handle >> 32);
	const int32_t ap = st->active_pos;
	const int32_t last_slot = stream_active_.back();
	stream_active_[static_cast<size_t>(ap)] = last_slot;
	stream_slots_[static_cast<size_t>(last_slot)].active_pos = ap;
	stream_active_.pop_back();
	st->active_pos = -1;
	st->gen = bump_gen(st->gen);
	st->particles.clear();
	stream_free_.push_back(slot);
}

int WeaponFxNative::stream_particle_count(int64_t p_handle) const {
	const StreamSlot *st = resolve_stream_const(p_handle);
	return st != nullptr ? static_cast<int>(st->particles.size()) : 0;
}

void WeaponFxNative::stream_clear(Object *p_sprite_fx_nat) {
	SpriteFxNative *sfx_nat = Object::cast_to<SpriteFxNative>(p_sprite_fx_nat);
	if (sfx_nat != nullptr) {
		for (int32_t slot : stream_active_) {
			for (const StreamParticle &sp : stream_slots_[static_cast<size_t>(slot)].particles) {
				sfx_nat->kill(sp.pool_id, sp.handle);
			}
		}
	}
	stream_slots_.clear();
	stream_active_.clear();
	stream_free_.clear();
}

void WeaponFxNative::step_streams(float p_delta, Object *p_sprite_fx_nat) {
	if (stream_active_.empty()) {
		return;
	}
	SpriteFxNative *sfx_nat = Object::cast_to<SpriteFxNative>(p_sprite_fx_nat);
	for (int32_t slot : stream_active_) {
		StreamSlot &st = stream_slots_[static_cast<size_t>(slot)];
		size_t pi = 0;
		size_t pn = st.particles.size();
		const float ss = st.ss;
		const float sa = st.sa;
		const float w = st.width;
		const float r = st.r;
		const float g = st.g;
		const float b = st.b;
		const float alpha = st.alpha;
		while (pi < pn) {
			StreamParticle &sp = st.particles[pi];
			sp.age += p_delta;
			const float t = sp.age / sp.dur;
			if (t >= 1.0f) {
				if (sfx_nat != nullptr) {
					sfx_nat->kill(sp.pool_id, sp.handle);
				}
				pn -= 1;
				if (pi < pn) {
					st.particles[pi] = st.particles[pn];
				}
				st.particles.pop_back();
				continue;
			}
			if (sfx_nat != nullptr) {
				const float px = sp.ax + (sp.bx - sp.ax) * t;
				const float py = sp.ay + (sp.by - sp.ay) * t + sp.arc_top * 4.0f * t * (1.0f - t);
				const float pz = sp.az + (sp.bz - sp.az) * t;
				const float sz = w * lerpf_val(ss, 1.0f, t);
				const float a_cur = alpha * lerpf_val(sa, 1.0f, t);
				sfx_nat->set_v3(sp.pool_id, sp.handle, SpriteFxNative::VEC_POS, Vector3(px, py, pz));
				sfx_nat->set_f(sp.pool_id, sp.handle, SpriteFxNative::FIELD_SIZE0, sz);
				sfx_nat->set_f(sp.pool_id, sp.handle, SpriteFxNative::FIELD_SIZE1, sz);
				sfx_nat->set_col(sp.pool_id, sp.handle, Color(r, g, b, a_cur));
			}
			pi += 1;
		}
	}
}

// --- Beams ---------------------------------------------------------------------------------------

void WeaponFxNative::beam_step_body(const Vector3 &p_from, const Vector3 &p_to,
		const Vector3 &p_cam_bx, const Vector3 &p_cam_by, const Vector3 &p_cam_bz, bool p_has_cam,
		int p_seg_n, float p_seg_w, float p_angle,
		const PackedInt32Array &p_pools, const PackedInt64Array &p_handles, Object *p_sprite_fx_nat) {
	SpriteFxNative *sfx_nat = Object::cast_to<SpriteFxNative>(p_sprite_fx_nat);
	if (sfx_nat == nullptr || p_seg_n <= 0) {
		return;
	}
	(void)p_cam_bx;
	(void)p_cam_by;
	(void)p_cam_bz;
	(void)p_has_cam;
	const int64_t n = std::min<int64_t>(p_seg_n, std::min(p_pools.size(), p_handles.size()));
	const Vector3 span = p_to - p_from;
	const float inv_n = 1.0f / static_cast<float>(p_seg_n);
	for (int64_t i = 0; i < n; ++i) {
		const float frac = (static_cast<float>(i) + 0.5f) * inv_n;
		const Vector3 pos = p_from + span * frac;
		const int32_t pid = p_pools[i];
		const int64_t ch = p_handles[i];
		sfx_nat->set_v3(pid, ch, SpriteFxNative::VEC_POS, pos);
		sfx_nat->set_f(pid, ch, SpriteFxNative::FIELD_SIZE0, p_seg_w);
		sfx_nat->set_f(pid, ch, SpriteFxNative::FIELD_SIZE1, p_seg_w);
		sfx_nat->set_f(pid, ch, SpriteFxNative::FIELD_SPIN, p_angle);
	}
}

// --- Combat Lights -------------------------------------------------------------------------------

void WeaponFxNative::lights_clear() {
	light_wants_.clear();
	stream_light_cells_.clear();
	fire_light_cells_.clear();
}

void WeaponFxNative::lights_push(float p_x, float p_y, float p_z, float p_r, float p_g, float p_b, float p_energy, float p_range) {
	LightWant w;
	w.x = p_x;
	w.y = p_y;
	w.z = p_z;
	w.r = p_r;
	w.g = p_g;
	w.b = p_b;
	w.energy = p_energy;
	w.range = p_range;
	w.score = 0.0f;
	light_wants_.push_back(w);
}

bool WeaponFxNative::lights_merge_stream(float p_mid_x, float p_mid_y, float p_mid_z, float p_mid_e, float p_mid_r,
		bool p_has_land, float p_land_x, float p_land_y, float p_land_z, float p_land_e, float p_land_r,
		float p_r, float p_g, float p_b) {
	const int32_t cx = static_cast<int32_t>(std::floor(p_mid_x / 3.0f));
	const int32_t cz = static_cast<int32_t>(std::floor(p_mid_z / 3.0f));
	if (!stream_light_cells_.empty()) {
		for (int32_t oz = -1; oz <= 1; ++oz) {
			for (int32_t ox = -1; ox <= 1; ++ox) {
				auto it = stream_light_cells_.find(pack_cell(cx + ox, cz + oz));
				if (it == stream_light_cells_.end()) {
					continue;
				}
				for (int32_t idx : it->second) {
					const LightWant &w = light_wants_[static_cast<size_t>(idx)];
					const float dx = w.x - p_mid_x;
					const float dy = w.y - p_mid_y;
					const float dz = w.z - p_mid_z;
					if (dx * dx + dy * dy + dz * dz < kStreamLightMergeSq) {
						return false;
					}
				}
			}
		}
	}
	const int32_t mid_idx = static_cast<int32_t>(light_wants_.size());
	lights_push(p_mid_x, p_mid_y, p_mid_z, p_r, p_g, p_b, p_mid_e, p_mid_r);
	stream_light_cells_[pack_cell(cx, cz)].push_back(mid_idx);
	if (p_has_land) {
		const int32_t land_idx = static_cast<int32_t>(light_wants_.size());
		lights_push(p_land_x, p_land_y, p_land_z, p_r, p_g, p_b, p_land_e, p_land_r);
		const int32_t lcx = static_cast<int32_t>(std::floor(p_land_x / 3.0f));
		const int32_t lcz = static_cast<int32_t>(std::floor(p_land_z / 3.0f));
		stream_light_cells_[pack_cell(lcx, lcz)].push_back(land_idx);
	}
	return true;
}

void WeaponFxNative::lights_merge_fire(float p_x, float p_y, float p_z, float p_r, float p_g, float p_b,
		float p_energy, float p_add_energy, float p_range, float p_max_energy, float p_max_range, float p_merge_size) {
	const float inv_m = p_merge_size > 0.001f ? (1.0f / p_merge_size) : 1.0f;
	const int32_t cx = static_cast<int32_t>(std::floor(p_x * inv_m));
	const int32_t cz = static_cast<int32_t>(std::floor(p_z * inv_m));
	const int64_t key = pack_cell(cx, cz);
	auto it = fire_light_cells_.find(key);
	if (it != fire_light_cells_.end()) {
		LightWant &w = light_wants_[static_cast<size_t>(it->second)];
		w.energy = std::min(w.energy + p_add_energy, p_max_energy);
		w.range = std::min(w.range + 0.5f, p_max_range);
		return;
	}
	const int32_t idx = static_cast<int32_t>(light_wants_.size());
	lights_push(p_x, p_y, p_z, p_r, p_g, p_b, p_energy, p_range);
	fire_light_cells_.emplace(key, idx);
}

int WeaponFxNative::lights_solve(const Vector3 &p_eye, int p_max_lights) {
	const int total = static_cast<int>(light_wants_.size());
	if (total <= 0 || p_max_lights <= 0) {
		lights_out_.resize(0);
		return 0;
	}
	for (LightWant &w : light_wants_) {
		const float dx = w.x - p_eye.x;
		const float dy = w.y - p_eye.y;
		const float dz = w.z - p_eye.z;
		const float dist = std::sqrt(dx * dx + dy * dy + dz * dz);
		const float denom = std::max(w.range, 0.1f) * std::sqrt(std::max(w.energy, 0.01f));
		w.score = dist / denom;
	}
	const int keep = std::min(total, p_max_lights);
	if (total > keep) {
		auto cmp = [](const LightWant &a, const LightWant &b) {
			return a.score < b.score;
		};
		std::partial_sort(light_wants_.begin(), light_wants_.begin() + keep, light_wants_.end(), cmp);
	}
	lights_out_.resize(static_cast<int64_t>(keep) * 9);
	float *out = lights_out_.ptrw();
	for (int i = 0; i < keep; ++i) {
		const LightWant &w = light_wants_[static_cast<size_t>(i)];
		float *dst = out + static_cast<int64_t>(i) * 9;
		dst[0] = w.x;
		dst[1] = w.y;
		dst[2] = w.z;
		dst[3] = w.r;
		dst[4] = w.g;
		dst[5] = w.b;
		dst[6] = w.energy;
		dst[7] = w.range;
		dst[8] = w.score;
	}
	return keep;
}

// --- Vehicle Tracks ------------------------------------------------------------------------------

void WeaponFxNative::emit_track_stamp(float px, float py, float yaw, float side_x, float local_z,
		float width, float length_tiles, float life, bool is_tank, const Color &col) {
	const Basis rot(Vector3(0.0f, 1.0f, 0.0f), yaw);
	const Vector3 offset = rot.xform(Vector3(side_x, 0.0f, local_z));
	const Vector3 orig(px + offset.x, 0.0f, py + offset.z);
	const int idx = track_cursor_;
	track_cursor_ = (track_cursor_ + 1) % MAX_TRACKS;
	if (track_used_ < MAX_TRACKS) {
		track_used_ += 1;
	}
	const Color cus(static_cast<float>(track_clock_), life, width, is_tank ? length_tiles : -length_tiles);
	pack_mm20(track_buf_.ptrw() + static_cast<int64_t>(idx) * TRACK_STRIDE, rot, orig, col, cus);
	const double until = track_elapsed_ + static_cast<double>(life) + 0.1;
	if (until > track_active_until_) {
		track_active_until_ = until;
	}
}

void WeaponFxNative::emit_dirt_stamp(const Vector3 &world_pos, const Vector3 &vel, float size,
		float life, int kind, const Color &col) {
	const float len_sq = vel.length_squared();
	const float len = len_sq > 0.0f ? std::sqrt(len_sq) : 0.0f;
	const float spd = clampf_val(len, 0.1f, 30.0f);
	const Vector3 dir = len_sq > 1e-6f ? (vel / spd) : Vector3(0.0f, 1.0f, 0.0f);
	const Vector3 up = std::abs(dir.y) < 0.95f ? Vector3(0.0f, 1.0f, 0.0f) : Vector3(0.0f, 0.0f, -1.0f);
	const Basis basis = Basis::looking_at(dir, up);
	const int idx = dirt_cursor_;
	dirt_cursor_ = (dirt_cursor_ + 1) % MAX_DIRT;
	if (dirt_used_ < MAX_DIRT) {
		dirt_used_ += 1;
	}
	const Color cus(static_cast<float>(track_clock_), life, size, static_cast<float>(kind) * 100.0f + spd);
	pack_mm20(dirt_buf_.ptrw() + static_cast<int64_t>(idx) * TRACK_STRIDE, basis, world_pos, col, cus);
	const double until = track_elapsed_ + static_cast<double>(life) + 0.1;
	if (until > dirt_active_until_) {
		dirt_active_until_ = until;
	}
}

void WeaponFxNative::emit_tank_dirt(const Vector3 &base, const Basis &rot, float left_kick_z, float right_kick_z,
		float spd_f, float wet, const Color &clod_color, const Color &dust_color) {
	for (int s_idx = 0; s_idx < 2; ++s_idx) {
		const float side = s_idx == 0 ? -1.0f : 1.0f;
		const float kz = s_idx == 0 ? left_kick_z : right_kick_z;
		for (int c = 0; c < 2; ++c) {
			const Vector3 local_at(
					side * (kTankTrackX + randf_range(-0.14f, 0.14f)),
					randf_range(0.08f, 0.16f),
					kz * (1.08f + randf_range(-0.12f, 0.10f)));
			const Vector3 local_vel(
					side * randf_range(0.55f, 1.75f),
					randf_range(2.2f, 4.5f) * (0.72f + 0.42f * spd_f),
					kz * randf_range(2.2f, 5.1f) * (0.68f + 0.48f * spd_f));
			Color cc = clod_color;
			cc.a = randf_range(0.86f, 1.0f);
			emit_dirt_stamp(base + rot.xform(local_at), rot.xform(local_vel),
					randf_range(0.18f, 0.32f), randf_range(0.38f, 0.64f), 0, cc);
		}
		if (randf_unit() < 0.48f) {
			const Vector3 edge_at(
					side * (kTankTrackX + 0.14f),
					randf_range(0.06f, 0.12f),
					kz * randf_range(-0.55f, 0.65f));
			const Vector3 edge_vel(
					side * randf_range(1.1f, 2.3f),
					randf_range(1.6f, 3.2f) * (0.75f + 0.35f * spd_f),
					kz * randf_range(0.8f, 2.4f));
			Color ec = clod_color;
			ec.a = randf_range(0.78f, 0.96f);
			emit_dirt_stamp(base + rot.xform(edge_at), rot.xform(edge_vel),
					randf_range(0.14f, 0.24f), randf_range(0.32f, 0.52f), 0, ec);
		}
		if (wet < 0.85f || randf_unit() < 0.45f) {
			const Vector3 dust_at(
					side * (kTankTrackX + randf_range(-0.12f, 0.12f)),
					0.16f,
					kz * 1.12f);
			const Vector3 dust_vel(
					side * randf_range(0.35f, 1.15f),
					randf_range(1.15f, 2.25f) * (0.70f + 0.35f * spd_f),
					kz * randf_range(1.2f, 2.7f) * (0.75f + 0.35f * spd_f));
			Color dc = dust_color;
			dc.a = randf_range(0.34f, 0.52f) * (1.0f - wet * 0.45f);
			emit_dirt_stamp(base + rot.xform(dust_at), rot.xform(dust_vel),
					randf_range(0.58f, 0.96f), randf_range(0.65f, 1.15f), 1, dc);
		}
	}
}

void WeaponFxNative::emit_car_dirt(const Vector3 &base, const Basis &rot, float kick_z,
		float spd_f, float wet, const Color &clod_color, const Color &dust_color) {
	for (int s_idx = 0; s_idx < 2; ++s_idx) {
		const float side = s_idx == 0 ? -1.0f : 1.0f;
		const Vector3 local_at(
				side * (kCarTrackX + randf_range(-0.08f, 0.08f)),
				randf_range(0.06f, 0.12f),
				kick_z * (0.85f + randf_range(-0.10f, 0.08f)));
		const Vector3 local_vel(
				side * randf_range(0.45f, 1.35f),
				randf_range(1.8f, 3.6f) * (0.75f + 0.40f * spd_f),
				kick_z * randf_range(2.6f, 5.8f) * (0.70f + 0.45f * spd_f));
		Color cc = clod_color;
		cc.a = randf_range(0.80f, 0.96f);
		emit_dirt_stamp(base + rot.xform(local_at), rot.xform(local_vel),
				randf_range(0.16f, 0.30f), randf_range(0.36f, 0.66f), 0, cc);
	}
	if (wet < 0.85f || randf_unit() < 0.40f) {
		const float side = randf_unit() < 0.5f ? -1.0f : 1.0f;
		const Vector3 dust_at(side * kCarTrackX, 0.14f, kick_z * 0.90f);
		const Vector3 dust_vel(
				side * randf_range(0.30f, 0.95f),
				randf_range(1.0f, 2.0f) * (0.75f + 0.35f * spd_f),
				kick_z * randf_range(1.4f, 3.0f));
		Color dc = dust_color;
		dc.a = randf_range(0.28f, 0.44f) * (1.0f - wet * 0.45f);
		emit_dirt_stamp(base + rot.xform(dust_at), rot.xform(dust_vel),
				randf_range(0.44f, 0.74f), randf_range(0.55f, 0.95f), 1, dc);
	}
}

bool WeaponFxNative::tracks_needs_step(int64_t p_unit, float p_px, float p_py, float p_yaw) const {
	auto it = track_vehicles_.find(p_unit);
	if (it == track_vehicles_.end() || !it->second.initialized) {
		return true;
	}
	const TrackVehicle &st = it->second;
	const float dx = p_px - st.last_x;
	const float dy = p_py - st.last_y;
	if (dx * dx + dy * dy > 1e-5f) {
		return true;
	}
	return std::abs(wrap_pi(p_yaw - st.last_yaw)) > 0.002f;
}

PackedFloat32Array WeaponFxNative::tracks_step_vehicle(int64_t p_unit, float p_px, float p_py, float p_yaw,
		float p_speed, bool p_is_tank, const String &p_ground_kind, const Color &p_ground_color,
		float p_delta, float p_gy, float p_wet, const RID &p_tracks_mm_rid, const RID &p_dirt_mm_rid) {
	PackedFloat32Array res;
	res.resize(11);
	auto pack_res = [&](const TrackVehicle &st, float tracks_emitted, float dirt_emitted) {
		res.set(0, static_cast<float>(track_used_));
		res.set(1, static_cast<float>(track_cursor_));
		res.set(2, static_cast<float>(dirt_used_));
		res.set(3, static_cast<float>(dirt_cursor_));
		res.set(4, static_cast<float>(track_active_until_));
		res.set(5, static_cast<float>(dirt_active_until_));
		res.set(6, st.left_dist);
		res.set(7, st.right_dist);
		res.set(8, st.dirt_dist);
		res.set(9, tracks_emitted);
		res.set(10, dirt_emitted);
	};

	if (p_delta <= 0.0f) {
		TrackVehicle empty;
		pack_res(empty, 0.0f, 0.0f);
		return res;
	}
	TrackVehicle &st = track_vehicles_[p_unit];
	st.last_seen = track_elapsed_;
	if (!st.initialized) {
		st.last_x = p_px;
		st.last_y = p_py;
		st.last_yaw = p_yaw;
		st.initialized = true;
		pack_res(st, 0.0f, 0.0f);
		return res;
	}

	const float prev_x = st.last_x;
	const float prev_y = st.last_y;
	const float prev_yaw = st.last_yaw;
	const float mx = p_px - prev_x;
	const float my = p_py - prev_y;
	const float dist = std::sqrt(mx * mx + my * my);
	const float turned = wrap_pi(p_yaw - prev_yaw);
	st.last_x = p_px;
	st.last_y = p_py;
	st.last_yaw = p_yaw;

	if (dist > kTeleportDist) {
		st.left_dist = 0.0f;
		st.right_dist = 0.0f;
		st.dirt_dist = 0.0f;
		pack_res(st, 0.0f, 0.0f);
		return res;
	}
	const GroundKind gk = classify_ground(p_ground_kind);
	if (gk == GK_WATER) {
		pack_res(st, 0.0f, 0.0f);
		return res;
	}

	const float track_x = p_is_tank ? kTankTrackX : kCarTrackX;
	const float turn_travel = std::abs(turned) * track_x;
	const float left_step = dist + turn_travel;
	const float right_step = dist + turn_travel;
	if (left_step < 0.002f && right_step < 0.002f) {
		pack_res(st, 0.0f, 0.0f);
		return res;
	}

	const bool paved = (gk == GK_PAVED);
	const Basis rot(Vector3(0.0f, 1.0f, 0.0f), p_yaw);
	const Vector3 fwd_v3 = rot.xform(Vector3(0.0f, 0.0f, -1.0f));
	const float signed_move = mx * fwd_v3.x + my * fwd_v3.z;
	const bool pivoting = p_is_tank && dist < 0.04f && std::abs(turned) > 0.004f;

	Color rut_color = compute_rut_color(gk, p_ground_color);
	float base_alpha = (p_is_tank ? 0.78f : 0.62f) * (paved ? 0.22f : 1.0f);
	if (pivoting && !paved) {
		base_alpha = std::min(base_alpha * 1.15f, 0.90f);
	}
	rut_color.a = base_alpha;

	const float track_w = p_is_tank ? kTankTrackW : kCarTrackW;
	const float track_l = p_is_tank ? kTankTrackL : kCarTrackL;
	const float track_life = p_is_tank ? kTankTrackLife : kCarTrackLife;
	const float rear_z = pivoting ? 0.0f : ((p_is_tank ? 0.26f : 0.42f) * (signed_move >= 0.0f ? 1.0f : -1.0f));

	st.left_dist += left_step;
	st.right_dist += right_step;
	int tracks_emitted = 0;

	int stamps_l = 0;
	const float denom_l = std::max(left_step, 0.001f);
	while (st.left_dist >= kTrackStride && stamps_l < kMaxStampsPerStep) {
		st.left_dist -= kTrackStride;
		stamps_l += 1;
		const float frac = 1.0f - clampf_val(st.left_dist / denom_l, 0.0f, 1.0f);
		const float spx = lerpf_val(prev_x, p_px, frac);
		const float spy = lerpf_val(prev_y, p_py, frac);
		const float sy = prev_yaw + turned * frac;
		const float z_off = rear_z + (pivoting ? randf_range(-0.22f, 0.22f) : 0.0f);
		emit_track_stamp(spx, spy, sy, -track_x, z_off, track_w, track_l, track_life, p_is_tank, rut_color);
		tracks_emitted += 1;
	}
	if (st.left_dist >= kTrackStride) {
		st.left_dist = std::fmod(st.left_dist, kTrackStride);
	}

	int stamps_r = 0;
	const float denom_r = std::max(right_step, 0.001f);
	while (st.right_dist >= kTrackStride && stamps_r < kMaxStampsPerStep) {
		st.right_dist -= kTrackStride;
		stamps_r += 1;
		const float frac = 1.0f - clampf_val(st.right_dist / denom_r, 0.0f, 1.0f);
		const float spx = lerpf_val(prev_x, p_px, frac);
		const float spy = lerpf_val(prev_y, p_py, frac);
		const float sy = prev_yaw + turned * frac;
		const float z_off = rear_z + (pivoting ? randf_range(-0.22f, 0.22f) : 0.0f);
		emit_track_stamp(spx, spy, sy, track_x, z_off, track_w, track_l, track_life, p_is_tank, rut_color);
		tracks_emitted += 1;
	}
	if (st.right_dist >= kTrackStride) {
		st.right_dist = std::fmod(st.right_dist, kTrackStride);
	}

	if (tracks_emitted > 0 && p_tracks_mm_rid.is_valid()) {
		RenderingServer::get_singleton()->multimesh_set_buffer(p_tracks_mm_rid, track_buf_);
	}

	if (paved) {
		pack_res(st, static_cast<float>(tracks_emitted), 0.0f);
		return res;
	}

	const float inst_speed = dist / p_delta;
	const float turn_rate = std::abs(turned) / p_delta;
	const bool moving_enough = p_is_tank
			? (std::max(p_speed, inst_speed) > 0.5f || turn_rate > 0.40f)
			: (std::max(p_speed, inst_speed) > 1.5f);
	if (!moving_enough) {
		pack_res(st, static_cast<float>(tracks_emitted), 0.0f);
		return res;
	}

	const float dirt_stride = p_is_tank ? kTankDirtStride : kCarDirtStride;
	st.dirt_dist += dist + (p_is_tank ? turn_travel : 0.0f);
	if (st.dirt_dist < dirt_stride) {
		pack_res(st, static_cast<float>(tracks_emitted), 0.0f);
		return res;
	}

	const Color clod_color = compute_clod_color(gk, p_ground_color, p_wet);
	const Color dust_color = lerp_col(p_ground_color, Color(0.72f, 0.66f, 0.56f, 1.0f), 0.30f);
	const float eff_speed = std::max(p_speed, (dist + turn_travel) / p_delta);
	const float spd_f = clampf_val(eff_speed / (p_is_tank ? 8.5f : 13.0f), 0.30f, 1.35f);
	const Vector3 base(p_px, p_gy, p_py);

	const float left_fwd = signed_move - turned * track_x;
	const float right_fwd = signed_move + turned * track_x;
	const float left_kick_z = left_fwd >= -0.001f ? 1.0f : -1.0f;
	const float right_kick_z = right_fwd >= -0.001f ? 1.0f : -1.0f;
	const float car_kick_z = signed_move >= -0.001f ? 1.0f : -1.0f;

	const int dirt_before = dirt_used_;
	const int cursor_before = dirt_cursor_;
	int steps = 0;
	while (st.dirt_dist >= dirt_stride && steps < kMaxDirtStepsPerFrame) {
		st.dirt_dist -= dirt_stride;
		steps += 1;
		if (p_is_tank) {
			emit_tank_dirt(base, rot, left_kick_z, right_kick_z, spd_f, p_wet, clod_color, dust_color);
		} else {
			emit_car_dirt(base, rot, car_kick_z, spd_f, p_wet, clod_color, dust_color);
		}
	}
	if (st.dirt_dist >= dirt_stride) {
		st.dirt_dist = std::fmod(st.dirt_dist, dirt_stride);
	}
	const bool dirt_changed = (dirt_used_ != dirt_before || dirt_cursor_ != cursor_before);
	if (dirt_changed && p_dirt_mm_rid.is_valid()) {
		RenderingServer::get_singleton()->multimesh_set_buffer(p_dirt_mm_rid, dirt_buf_);
	}

	pack_res(st, static_cast<float>(tracks_emitted), dirt_changed ? 1.0f : 0.0f);
	return res;
}

PackedInt32Array WeaponFxNative::tracks_tick(float p_delta, bool p_enabled,
		const RID &p_tracks_mm_rid, const RID &p_dirt_mm_rid) {
	(void)p_tracks_mm_rid;
	(void)p_dirt_mm_rid;
	pruned_units_.resize(0);
	if (p_delta > 0.0f) {
		track_elapsed_ += static_cast<double>(p_delta);
		track_clock_ = std::fmod(track_elapsed_, kClockWrap);
		if (track_clock_ < 0.0) {
			track_clock_ += kClockWrap;
		}
		track_prune_timer_ += static_cast<double>(p_delta);
		if (track_prune_timer_ >= 1.0) {
			track_prune_timer_ = 0.0;
			for (auto it = track_vehicles_.begin(); it != track_vehicles_.end();) {
				if (track_elapsed_ - it->second.last_seen > kStaleTimeout) {
					pruned_units_.push_back(it->first);
					it = track_vehicles_.erase(it);
				} else {
					++it;
				}
			}
		}
	}

	const bool tracks_live = p_enabled && track_used_ > 0 && track_elapsed_ < track_active_until_;
	if (!tracks_live && track_used_ > 0) {
		track_used_ = 0;
		track_cursor_ = 0;
	}
	const bool dirt_live = p_enabled && dirt_used_ > 0 && track_elapsed_ < dirt_active_until_;
	if (!dirt_live && dirt_used_ > 0) {
		dirt_used_ = 0;
		dirt_cursor_ = 0;
	}

	PackedInt32Array out;
	out.resize(6);
	out.set(0, tracks_live ? 1 : 0);
	out.set(1, dirt_live ? 1 : 0);
	out.set(2, track_used_);
	out.set(3, track_cursor_);
	out.set(4, dirt_used_);
	out.set(5, dirt_cursor_);
	return out;
}

void WeaponFxNative::tracks_clear() {
	track_vehicles_.clear();
	track_cursor_ = 0;
	track_used_ = 0;
	track_active_until_ = 0.0;
	dirt_cursor_ = 0;
	dirt_used_ = 0;
	dirt_active_until_ = 0.0;
	pruned_units_.resize(0);
}

void WeaponFxNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("dedup_record", "name", "x", "z", "now_msec", "range"), &WeaponFxNative::dedup_record);
	ClassDB::bind_method(D_METHOD("dedup_has", "name", "x", "z", "cutoff_msec", "range"), &WeaponFxNative::dedup_has);
	ClassDB::bind_method(D_METHOD("dedup_prune", "cutoff_msec"), &WeaponFxNative::dedup_prune);
	ClassDB::bind_method(D_METHOD("dedup_clear"), &WeaponFxNative::dedup_clear);
	ClassDB::bind_method(D_METHOD("dedup_size"), &WeaponFxNative::dedup_size);

	ClassDB::bind_method(D_METHOD("tracer_add", "a", "b", "col", "fx_opt"), &WeaponFxNative::tracer_add);
	ClassDB::bind_method(D_METHOD("tracer_step", "delta", "cam_pos", "has_cam", "mm_rid"), &WeaponFxNative::tracer_step);
	ClassDB::bind_method(D_METHOD("tracer_clear"), &WeaponFxNative::tracer_clear);
	ClassDB::bind_method(D_METHOD("tracer_count"), &WeaponFxNative::tracer_count);
	ClassDB::bind_method(D_METHOD("tracer_buffer"), &WeaponFxNative::tracer_buffer);

	ClassDB::bind_method(D_METHOD("flyer_add", "user_id", "kind", "px", "pz", "first_x", "first_z", "at_msec",
								 "near_shooter", "landing", "card_pools", "card_handles", "shadow_pool", "shadow_handle", "smk_rates"),
			&WeaponFxNative::flyer_add);
	ClassDB::bind_method(D_METHOD("flyer_update", "handle", "px", "pz", "vx", "vz", "at_msec"), &WeaponFxNative::flyer_update);
	ClassDB::bind_method(D_METHOD("flyer_remove", "handle"), &WeaponFxNative::flyer_remove);
	ClassDB::bind_method(D_METHOD("flyer_clear"), &WeaponFxNative::flyer_clear);
	ClassDB::bind_method(D_METHOD("step_flyers", "delta", "now_msec", "has_cam", "cam_pos", "cam_bx", "cam_by",
								 "cam_planes_abcd", "lift_margin", "has_avatar", "avatar_pos", "fx_opt", "sprite_fx_nat"),
			&WeaponFxNative::step_flyers);
	ClassDB::bind_method(D_METHOD("get_flyer_smoke_ids"), &WeaponFxNative::get_flyer_smoke_ids);
	ClassDB::bind_method(D_METHOD("get_flyer_smoke_vecs"), &WeaponFxNative::get_flyer_smoke_vecs);

	ClassDB::bind_method(D_METHOD("stream_add", "ss", "sa", "width", "tint"), &WeaponFxNative::stream_add);
	ClassDB::bind_method(D_METHOD("stream_set_style", "handle", "ss", "sa", "width", "tint"), &WeaponFxNative::stream_set_style);
	ClassDB::bind_method(D_METHOD("stream_add_particle", "handle", "pool_id", "card_handle", "dur", "from", "to", "arc_top"),
			&WeaponFxNative::stream_add_particle);
	ClassDB::bind_method(D_METHOD("stream_remove", "handle", "sprite_fx_nat"), &WeaponFxNative::stream_remove);
	ClassDB::bind_method(D_METHOD("stream_particle_count", "handle"), &WeaponFxNative::stream_particle_count);
	ClassDB::bind_method(D_METHOD("stream_clear", "sprite_fx_nat"), &WeaponFxNative::stream_clear);
	ClassDB::bind_method(D_METHOD("step_streams", "delta", "sprite_fx_nat"), &WeaponFxNative::step_streams);

	ClassDB::bind_method(D_METHOD("beam_step_body", "from", "to", "cam_bx", "cam_by", "cam_bz", "has_cam",
								 "seg_n", "seg_w", "angle", "pools", "handles", "sprite_fx_nat"),
			&WeaponFxNative::beam_step_body);

	ClassDB::bind_method(D_METHOD("lights_clear"), &WeaponFxNative::lights_clear);
	ClassDB::bind_method(D_METHOD("lights_push", "x", "y", "z", "r", "g", "b", "energy", "range"), &WeaponFxNative::lights_push);
	ClassDB::bind_method(D_METHOD("lights_merge_stream", "mid_x", "mid_y", "mid_z", "mid_e", "mid_r",
								 "has_land", "land_x", "land_y", "land_z", "land_e", "land_r", "r", "g", "b"),
			&WeaponFxNative::lights_merge_stream);
	ClassDB::bind_method(D_METHOD("lights_merge_fire", "x", "y", "z", "r", "g", "b", "energy", "add_energy", "range",
								 "max_energy", "max_range", "merge_size"),
			&WeaponFxNative::lights_merge_fire);
	ClassDB::bind_method(D_METHOD("lights_solve", "eye", "max_lights"), &WeaponFxNative::lights_solve);
	ClassDB::bind_method(D_METHOD("lights_get_out"), &WeaponFxNative::lights_get_out);

	ClassDB::bind_method(D_METHOD("tracks_needs_step", "unit", "px", "py", "yaw"), &WeaponFxNative::tracks_needs_step);
	ClassDB::bind_method(D_METHOD("tracks_step_vehicle", "unit", "px", "py", "yaw", "speed", "is_tank",
								 "ground_kind", "ground_color", "delta", "gy", "wet", "tracks_mm_rid", "dirt_mm_rid"),
			&WeaponFxNative::tracks_step_vehicle);
	ClassDB::bind_method(D_METHOD("tracks_tick", "delta", "enabled", "tracks_mm_rid", "dirt_mm_rid"), &WeaponFxNative::tracks_tick);
	ClassDB::bind_method(D_METHOD("tracks_get_pruned_units"), &WeaponFxNative::tracks_get_pruned_units);
	ClassDB::bind_method(D_METHOD("tracks_clear"), &WeaponFxNative::tracks_clear);
	ClassDB::bind_method(D_METHOD("tracks_get_elapsed"), &WeaponFxNative::tracks_get_elapsed);
	ClassDB::bind_method(D_METHOD("tracks_get_clock"), &WeaponFxNative::tracks_get_clock);
	ClassDB::bind_method(D_METHOD("tracks_get_track_used"), &WeaponFxNative::tracks_get_track_used);
	ClassDB::bind_method(D_METHOD("tracks_get_track_cursor"), &WeaponFxNative::tracks_get_track_cursor);
	ClassDB::bind_method(D_METHOD("tracks_get_dirt_used"), &WeaponFxNative::tracks_get_dirt_used);
	ClassDB::bind_method(D_METHOD("tracks_get_dirt_cursor"), &WeaponFxNative::tracks_get_dirt_cursor);
	ClassDB::bind_method(D_METHOD("tracks_get_track_buffer"), &WeaponFxNative::tracks_get_track_buffer);
	ClassDB::bind_method(D_METHOD("tracks_get_dirt_buffer"), &WeaponFxNative::tracks_get_dirt_buffer);
}
