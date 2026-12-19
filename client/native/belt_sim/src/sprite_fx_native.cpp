// SPDX-License-Identifier: GPL-3.0-or-later
// SpriteFxNative: see sprite_fx_native.h.
#include "sprite_fx_native.h"

#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>

using namespace godot;

static inline int64_t pack_handle(int32_t slot, uint32_t gen) {
	return (static_cast<int64_t>(slot) << 32) | static_cast<int64_t>(gen);
}

static inline uint32_t bump_gen(uint32_t g) {
	g += 1u;
	return g == 0u ? 1u : g;
}

bool SpriteFxNative::resolve_slot(int pool_id, int64_t handle, Pool *&out_pool, int32_t &out_slot) const {
	if (pool_id < 0 || pool_id >= static_cast<int>(pools_.size()) || handle < 0) {
		return false;
	}
	Pool *p = const_cast<Pool *>(&pools_[static_cast<size_t>(pool_id)]);
	int32_t slot = static_cast<int32_t>(handle >> 32);
	uint32_t g = static_cast<uint32_t>(handle & 0xFFFFFFFFLL);
	if (slot < 0 || slot >= p->capacity || g == 0u) {
		return false;
	}
	if (p->active_pos[slot] < 0 || p->gen[slot] != g) {
		return false;
	}
	out_pool = p;
	out_slot = slot;
	return true;
}

int SpriteFxNative::add_pool(int capacity, float aspect, int frames, bool cyclic, bool flat, float fade_in, float fade_out) {
	Pool p;
	p.capacity = std::max(capacity, 1);
	p.aspect = aspect;
	p.frames = std::max(frames, 1);
	p.frames_f = static_cast<float>(p.frames);
	p.max_frame = p.frames_f - 1.0f;
	p.cyclic = cyclic;
	p.flat = flat;
	p.fade_in_cut = fade_in > 0.0f ? fade_in : -1.0f;
	p.inv_fade_in = fade_in > 0.0f ? 1.0f / fade_in : 0.0f;
	p.fade_out_start = fade_out > 0.0f ? 1.0f - fade_out : 2.0f;
	p.inv_fade_out = fade_out > 0.0f ? 1.0f / fade_out : 0.0f;

	size_t cap = static_cast<size_t>(p.capacity);
	p.pos_x.assign(cap, 0.0f);
	p.pos_y.assign(cap, 0.0f);
	p.pos_z.assign(cap, 0.0f);
	p.vel_x.assign(cap, 0.0f);
	p.vel_y.assign(cap, 0.0f);
	p.vel_z.assign(cap, 0.0f);
	p.age.assign(cap, 0.0f);
	p.life.assign(cap, 1.0f);
	p.size0.assign(cap, 1.0f);
	p.size1.assign(cap, 1.0f);
	p.spin.assign(cap, 0.0f);
	p.spin_rate.assign(cap, 0.0f);
	p.col_r.assign(cap, 1.0f);
	p.col_g.assign(cap, 1.0f);
	p.col_b.assign(cap, 1.0f);
	p.col_a.assign(cap, 1.0f);
	p.frame.assign(cap, 0.0f);
	p.fps.assign(cap, 15.0f);
	p.rise.assign(cap, 0.0f);
	p.drag.assign(cap, 0.0f);
	p.angle.assign(cap, 0.0f);
	p.gen.assign(cap, 1u);
	p.active_pos.assign(cap, -1);
	p.active_slots.reserve(cap);
	p.free_slots.reserve(cap);
	for (int i = p.capacity - 1; i >= 0; --i) {
		p.free_slots.push_back(i);
	}

	p.buffer.resize(p.capacity * STRIDE);
	float *bp = p.buffer.ptrw();
	std::memset(bp, 0, cap * STRIDE * sizeof(float));
	int one_idx = flat ? 6 : 10;
	for (int k = 0; k < p.capacity; ++k) {
		bp[k * STRIDE + one_idx] = 1.0f;
	}

	int id = static_cast<int>(pools_.size());
	pools_.push_back(std::move(p));
	return id;
}

int64_t SpriteFxNative::emit(int pool_id, const Vector3 &pos, float width, float life, const Color &color, float init_frame, bool fx_opt) {
	if (pool_id < 0 || pool_id >= static_cast<int>(pools_.size())) {
		return -1;
	}
	Pool &p = pools_[static_cast<size_t>(pool_id)];
	int32_t s = -1;
	if (!p.free_slots.empty()) {
		s = p.free_slots.back();
		p.free_slots.pop_back();
		p.active_pos[s] = static_cast<int32_t>(p.active_slots.size());
		p.active_slots.push_back(s);
	} else if (fx_opt) {
		if (p.cursor >= p.capacity) {
			p.cursor = 0;
		}
		s = p.cursor;
		p.cursor += 1;
		if (p.cursor >= p.capacity) {
			p.cursor = 0;
		}
	} else {
		while (!p.fifo.empty()) {
			auto front = p.fifo.front();
			p.fifo.pop_front();
			if (p.active_pos[front.first] >= 0 && p.gen[front.first] == front.second) {
				s = front.first;
				break;
			}
		}
		if (s < 0) {
			s = p.active_slots[0];
		}
		// Maintain FIFO order in active_slots by moving overwritten slot to the back.
		int32_t ap = p.active_pos[s];
		int32_t last_pos = static_cast<int32_t>(p.active_slots.size()) - 1;
		if (ap >= 0 && ap < last_pos) {
			std::memmove(&p.active_slots[ap], &p.active_slots[ap + 1],
					static_cast<size_t>(last_pos - ap) * sizeof(int32_t));
			for (int32_t k = ap; k < last_pos; ++k) {
				p.active_pos[p.active_slots[k]] = k;
			}
			p.active_slots[last_pos] = s;
			p.active_pos[s] = last_pos;
		}
	}

	uint32_t g = bump_gen(p.gen[s]);
	p.gen[s] = g;
	p.pos_x[s] = pos.x;
	p.pos_y[s] = pos.y;
	p.pos_z[s] = pos.z;
	p.vel_x[s] = 0.0f;
	p.vel_y[s] = 0.0f;
	p.vel_z[s] = 0.0f;
	p.age[s] = 0.0f;
	p.life[s] = std::max(life, 0.01f);
	p.size0[s] = width;
	p.size1[s] = width;
	p.spin[s] = 0.0f;
	p.spin_rate[s] = 0.0f;
	p.col_r[s] = color.r;
	p.col_g[s] = color.g;
	p.col_b[s] = color.b;
	p.col_a[s] = color.a;
	p.frame[s] = init_frame;
	p.fps[s] = 15.0f;
	p.rise[s] = 0.0f;
	p.drag[s] = 0.0f;
	p.angle[s] = 0.0f;
	if (!fx_opt) {
		p.fifo.emplace_back(s, g);
	}
	p.dirty = true;
	return pack_handle(s, g);
}

bool SpriteFxNative::kill(int pool_id, int64_t handle) {
	Pool *p = nullptr;
	int32_t s = -1;
	if (!resolve_slot(pool_id, handle, p, s)) {
		return false;
	}
	p->age[s] = p->life[s];
	p->dirty = true;
	return true;
}

int SpriteFxNative::step_pool(int pool_id, float delta, const RID &mm_rid, bool held, bool fx_opt) {
	if (pool_id < 0 || pool_id >= static_cast<int>(pools_.size())) {
		return 0;
	}
	Pool &p = pools_[static_cast<size_t>(pool_id)];
	if (held && fx_opt && !p.dirty) {
		return p.shown;
	}
	int n = static_cast<int>(p.active_slots.size());
	if (n == 0) {
		p.dirty = false;
		if (p.shown != 0) {
			p.shown = 0;
		}
		return 0;
	}

	const float aspect = p.aspect;
	const bool cyclic = p.cyclic;
	const bool flat = p.flat;
	const float fade_in_cut = p.fade_in_cut;
	const float inv_fade_in = p.inv_fade_in;
	const float fade_out_start = p.fade_out_start;
	const float inv_fade_out = p.inv_fade_out;
	const float frames_f = p.frames_f;
	const float max_frame = p.max_frame;
	const bool move = delta > 0.0f;

	float *buf = p.buffer.ptrw();
	int i = 0;
	int o = 0;
	while (i < n) {
		int32_t s = p.active_slots[static_cast<size_t>(i)];
		float age = p.age[s] + delta;
		float life = p.life[s];
		if (age >= life) {
			p.age[s] = age;
			p.gen[s] = bump_gen(p.gen[s]);
			p.active_pos[s] = -1;
			p.free_slots.push_back(s);
			n -= 1;
			if (i < n) {
				int32_t moved = p.active_slots[static_cast<size_t>(n)];
				p.active_slots[static_cast<size_t>(i)] = moved;
				p.active_pos[moved] = i;
			}
			p.active_slots.pop_back();
			continue;
		}
		p.age[s] = age;

		float px = p.pos_x[s];
		float py = p.pos_y[s];
		float pz = p.pos_z[s];
		float spin = p.spin[s];
		if (move) {
			float vx = p.vel_x[s];
			float vy = p.vel_y[s];
			float vz = p.vel_z[s];
			float rise = p.rise[s];
			float drag = p.drag[s];
			if (rise != 0.0f || drag > 0.0f) {
				if (rise != 0.0f) {
					vy += rise * delta;
				}
				if (drag > 0.0f) {
					float f = std::max(0.0f, 1.0f - drag * delta);
					vx *= f;
					vy *= f;
					vz *= f;
				}
				p.vel_x[s] = vx;
				p.vel_y[s] = vy;
				p.vel_z[s] = vz;
			}
			if (vx != 0.0f || vy != 0.0f || vz != 0.0f) {
				px += vx * delta;
				py += vy * delta;
				pz += vz * delta;
				p.pos_x[s] = px;
				p.pos_y[s] = py;
				p.pos_z[s] = pz;
			}
			float sr = p.spin_rate[s];
			if (sr != 0.0f) {
				spin += sr * delta;
				p.spin[s] = spin;
			}
		}

		float t = age / life;
		float s0 = p.size0[s];
		float w = s0 + (p.size1[s] - s0) * t;
		float h = w * aspect;
		float a = p.col_a[s];
		if (t < fade_in_cut) {
			a *= t * inv_fade_in;
		}
		if (t > fade_out_start) {
			a *= (1.0f - t) * inv_fade_out;
		}
		float frame_val;
		if (cyclic) {
			frame_val = std::fmod(p.frame[s] + age * p.fps[s], frames_f);
		} else if (flat) {
			frame_val = p.frame[s];
		} else {
			frame_val = std::min(max_frame, t * frames_f);
		}

		if (flat) {
			float ang = p.angle[s];
			float cs = std::cos(ang);
			float sn = std::sin(ang);
			buf[o] = cs * w;
			buf[o + 1] = -sn * h;
			buf[o + 3] = px;
			buf[o + 7] = py;
			buf[o + 8] = -sn * w;
			buf[o + 9] = -cs * h;
			buf[o + 11] = pz;
		} else {
			buf[o] = w;
			buf[o + 3] = px;
			buf[o + 5] = h;
			buf[o + 7] = py;
			buf[o + 11] = pz;
		}
		buf[o + 12] = p.col_r[s];
		buf[o + 13] = p.col_g[s];
		buf[o + 14] = p.col_b[s];
		buf[o + 15] = a;
		buf[o + 16] = frame_val;
		buf[o + 18] = spin;

		i += 1;
		o += STRIDE;
	}

	p.dirty = false;
	if (n > 0) {
		if (mm_rid.is_valid()) {
			RenderingServer::get_singleton()->multimesh_set_buffer(mm_rid, p.buffer);
		}
		p.shown = n;
	} else if (p.shown != 0) {
		p.shown = 0;
	}
	return n;
}

void SpriteFxNative::set_v3(int pool_id, int64_t handle, int field, const Vector3 &val) {
	Pool *p = nullptr;
	int32_t s = -1;
	if (!resolve_slot(pool_id, handle, p, s)) {
		return;
	}
	if (field == VEC_POS) {
		p->pos_x[s] = val.x;
		p->pos_y[s] = val.y;
		p->pos_z[s] = val.z;
	} else if (field == VEC_VEL) {
		p->vel_x[s] = val.x;
		p->vel_y[s] = val.y;
		p->vel_z[s] = val.z;
	}
	p->dirty = true;
}

Vector3 SpriteFxNative::get_v3(int pool_id, int64_t handle, int field, const Vector3 &fallback) const {
	Pool *p = nullptr;
	int32_t s = -1;
	if (!resolve_slot(pool_id, handle, p, s)) {
		return fallback;
	}
	if (field == VEC_POS) {
		return Vector3(p->pos_x[s], p->pos_y[s], p->pos_z[s]);
	}
	if (field == VEC_VEL) {
		return Vector3(p->vel_x[s], p->vel_y[s], p->vel_z[s]);
	}
	return fallback;
}

void SpriteFxNative::set_col(int pool_id, int64_t handle, const Color &val) {
	Pool *p = nullptr;
	int32_t s = -1;
	if (!resolve_slot(pool_id, handle, p, s)) {
		return;
	}
	p->col_r[s] = val.r;
	p->col_g[s] = val.g;
	p->col_b[s] = val.b;
	p->col_a[s] = val.a;
	p->dirty = true;
}

Color SpriteFxNative::get_col(int pool_id, int64_t handle, const Color &fallback) const {
	Pool *p = nullptr;
	int32_t s = -1;
	if (!resolve_slot(pool_id, handle, p, s)) {
		return fallback;
	}
	return Color(p->col_r[s], p->col_g[s], p->col_b[s], p->col_a[s]);
}

void SpriteFxNative::set_f(int pool_id, int64_t handle, int field, float val) {
	Pool *p = nullptr;
	int32_t s = -1;
	if (!resolve_slot(pool_id, handle, p, s)) {
		return;
	}
	switch (field) {
		case FIELD_AGE: p->age[s] = val; break;
		case FIELD_LIFE: p->life[s] = val; break;
		case FIELD_SIZE0: p->size0[s] = val; break;
		case FIELD_SIZE1: p->size1[s] = val; break;
		case FIELD_SPIN: p->spin[s] = val; break;
		case FIELD_SPIN_RATE: p->spin_rate[s] = val; break;
		case FIELD_FRAME: p->frame[s] = val; break;
		case FIELD_FPS: p->fps[s] = val; break;
		case FIELD_RISE: p->rise[s] = val; break;
		case FIELD_DRAG: p->drag[s] = val; break;
		case FIELD_ANGLE: p->angle[s] = val; break;
		default: return;
	}
	p->dirty = true;
}

float SpriteFxNative::get_f(int pool_id, int64_t handle, int field, float fallback) const {
	Pool *p = nullptr;
	int32_t s = -1;
	if (!resolve_slot(pool_id, handle, p, s)) {
		return fallback;
	}
	switch (field) {
		case FIELD_AGE: return p->age[s];
		case FIELD_LIFE: return p->life[s];
		case FIELD_SIZE0: return p->size0[s];
		case FIELD_SIZE1: return p->size1[s];
		case FIELD_SPIN: return p->spin[s];
		case FIELD_SPIN_RATE: return p->spin_rate[s];
		case FIELD_FRAME: return p->frame[s];
		case FIELD_FPS: return p->fps[s];
		case FIELD_RISE: return p->rise[s];
		case FIELD_DRAG: return p->drag[s];
		case FIELD_ANGLE: return p->angle[s];
		default: return fallback;
	}
}

int SpriteFxNative::pool_count(int pool_id) const {
	if (pool_id < 0 || pool_id >= static_cast<int>(pools_.size())) {
		return 0;
	}
	return static_cast<int>(pools_[static_cast<size_t>(pool_id)].active_slots.size());
}

PackedFloat32Array SpriteFxNative::pool_buffer(int pool_id) const {
	if (pool_id < 0 || pool_id >= static_cast<int>(pools_.size())) {
		return PackedFloat32Array();
	}
	return pools_[static_cast<size_t>(pool_id)].buffer;
}

int SpriteFxNative::count() const {
	int total = 0;
	for (const Pool &p : pools_) {
		total += static_cast<int>(p.active_slots.size());
	}
	return total;
}

void SpriteFxNative::clear() {
	for (Pool &p : pools_) {
		for (int32_t s : p.active_slots) {
			p.gen[s] = bump_gen(p.gen[s]);
			p.active_pos[s] = -1;
		}
		p.active_slots.clear();
		p.free_slots.clear();
		p.free_slots.reserve(static_cast<size_t>(p.capacity));
		for (int i = p.capacity - 1; i >= 0; --i) {
			p.free_slots.push_back(i);
		}
		p.fifo.clear();
		p.cursor = 0;
		p.shown = 0;
		p.dirty = false;
	}
}

void SpriteFxNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("add_pool", "capacity", "aspect", "frames", "cyclic", "flat", "fade_in", "fade_out"), &SpriteFxNative::add_pool);
	ClassDB::bind_method(D_METHOD("emit", "pool_id", "pos", "width", "life", "color", "init_frame", "fx_opt"), &SpriteFxNative::emit);
	ClassDB::bind_method(D_METHOD("kill", "pool_id", "handle"), &SpriteFxNative::kill);
	ClassDB::bind_method(D_METHOD("step_pool", "pool_id", "delta", "mm_rid", "held", "fx_opt"), &SpriteFxNative::step_pool);
	ClassDB::bind_method(D_METHOD("set_v3", "pool_id", "handle", "field", "val"), &SpriteFxNative::set_v3);
	ClassDB::bind_method(D_METHOD("get_v3", "pool_id", "handle", "field", "fallback"), &SpriteFxNative::get_v3);
	ClassDB::bind_method(D_METHOD("set_col", "pool_id", "handle", "val"), &SpriteFxNative::set_col);
	ClassDB::bind_method(D_METHOD("get_col", "pool_id", "handle", "fallback"), &SpriteFxNative::get_col);
	ClassDB::bind_method(D_METHOD("set_f", "pool_id", "handle", "field", "val"), &SpriteFxNative::set_f);
	ClassDB::bind_method(D_METHOD("get_f", "pool_id", "handle", "field", "fallback"), &SpriteFxNative::get_f);
	ClassDB::bind_method(D_METHOD("pool_count", "pool_id"), &SpriteFxNative::pool_count);
	ClassDB::bind_method(D_METHOD("pool_buffer", "pool_id"), &SpriteFxNative::pool_buffer);
	ClassDB::bind_method(D_METHOD("count"), &SpriteFxNative::count);
	ClassDB::bind_method(D_METHOD("clear"), &SpriteFxNative::clear);
}
