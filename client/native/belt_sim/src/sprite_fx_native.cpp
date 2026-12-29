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

// Bits thrown about (blood, metal, leaves): `strip` frames to a variation, each card staying in its own, and
// cards that come down on the ground stop turning there; `ground_drag` slows their slide (below 0: they stick).
void SpriteFxNative::pool_lands(int pool_id, int strip, float ground_drag) {
	if (pool_id < 0 || pool_id >= static_cast<int>(pools_.size())) {
		return;
	}
	Pool &p = pools_[static_cast<size_t>(pool_id)];
	p.strip = static_cast<float>(std::max(strip, 1));
	p.ground_drag = ground_drag;
	p.tail.assign(static_cast<size_t>(p.capacity), Tail());
}

void SpriteFxNative::begin_frame(int bits) {
	bits_left_ = bits;
	for (Pool &p : pools_) {
		p.thrown = 0;
	}
}

// Everything one effect throws about, in one call: rows as BitField says, `share` of each count (fewer far off).
// At most begin_frame's number in a frame, and in no pool more than it holds: more would only overwrite each other.
// `tails`: nothing, or TAIL_ROW floats for each row, the streak its cards draw behind them (create-particle's tail_length).
int SpriteFxNative::throw_bits(const PackedInt32Array &pools, const PackedFloat32Array &rows, const Vector3 &at, float share,
		const PackedFloat32Array &tails) {
	const float *v = rows.ptr();
	const int32_t *ids = pools.ptr();
	const int64_t n = rows.size() / BIT_ROW;
	const float *streaks = tails.size() >= n * TAIL_ROW ? tails.ptr() : nullptr;
	int made = 0;
	for (int64_t k = 0; k < n && bits_left_ > 0; ++k, v += BIT_ROW) {
		const int first = static_cast<int>(v[BIT_POOL]);
		const int kinds = static_cast<int>(v[BIT_NPOOLS]);
		if (kinds < 1 || first < 0 || first + kinds > pools.size() || rnd() >= v[BIT_CHANCE]) {
			continue;
		}
		const int id = ids[first + std::min(static_cast<int>(rnd() * static_cast<float>(kinds)), kinds - 1)];
		if (id < 0 || id >= static_cast<int>(pools_.size())) {
			continue;
		}
		Pool &p = pools_[static_cast<size_t>(id)];
		const float want = dev(v[BIT_COUNT], v[BIT_COUNT_DEV]) * share;
		int count = static_cast<int>(want + rnd()); // (a share of one leaf is a leaf now and then)
		count = std::min({ count, bits_left_, p.capacity - p.thrown });
		if (count <= 0) {
			continue;
		}
		p.thrown += count;
		bits_left_ -= count;
		made += count;
		const int strips = std::max(1, static_cast<int>(p.frames_f / std::max(p.strip, 1.0f)));
		const int offsets = std::min(static_cast<int>(v[BIT_NOFF]), 8);
		const Color color(v[BIT_R], v[BIT_G], v[BIT_B], v[BIT_A]);
		for (int i = 0; i < count; ++i) {
			float x = v[BIT_X0] + (v[BIT_X1] - v[BIT_X0]) * rnd();
			float z = v[BIT_Y0] + (v[BIT_Y1] - v[BIT_Y0]) * rnd();
			if (offsets > 0) {
				const float *o = v + BIT_OFFSETS + 2 * std::min(static_cast<int>(rnd() * static_cast<float>(offsets)), offsets - 1);
				x += o[0];
				z += o[1];
			}
			const float high = std::max(dev(v[BIT_HEIGHT], v[BIT_HEIGHT_DEV]), 0.0f);
			// (One after the other: within one expression each compiler may draw them in its own order.)
			const float strip = std::floor(rnd() * static_cast<float>(strips));
			const float frame = strip * p.strip + std::floor(rnd() * p.strip);
			const int64_t h = emit(id, Vector3(at.x + x, at.y + high + GROUND_Y + 0.01f, at.z + z), v[BIT_WIDTH], v[BIT_LIFE], color, frame, true);
			const int32_t s = static_cast<int32_t>(h >> 32);
			const float far = std::sqrt(x * x + z * z);
			const float turn = rnd() * 6.2831853f;
			const float ax = far > 0.001f ? x / far : std::cos(turn);
			const float az = far > 0.001f ? z / far : std::sin(turn);
			const float speed = dev(v[BIT_AWAY], v[BIT_AWAY_DEV]);
			p.vel_x[s] = ax * speed;
			p.vel_z[s] = az * speed;
			p.vel_y[s] = dev(v[BIT_UP], v[BIT_UP_DEV]);
			p.rise[s] = v[BIT_GRAVITY];
			p.drag[s] = v[BIT_DRAG];
			p.fps[s] = std::max(dev(v[BIT_FPS], v[BIT_FPS_DEV]), 0.0f);
			p.age[s] = -rnd() * v[BIT_OVER];
			const float *q = streaks != nullptr ? streaks + k * TAIL_ROW : nullptr;
			if (q != nullptr && (q[0] > 0.0f || q[1] > 0.0f) && !p.tail.empty()) {
				Tail &t = p.tail[static_cast<size_t>(s)];
				t.len = std::clamp(dev(q[0], q[1]), 0.0f, 100.0f) / 60.0f; // (the prototype docs: capped to 100)
				t.width = q[2];
				t.r = q[3];
				t.g = q[4];
				t.b = q[5];
				t.a = q[6];
			}
		}
	}
	return made;
}

// Adds the pieces of slot `s`'s streak to what its pool draws: back along its flight from where it is (or hit the ground),
// thinning out to nothing at its end.
void SpriteFxNative::add_tail(Pool &p, int32_t s, float age, float alpha) {
	const Tail &t = p.tail[static_cast<size_t>(s)];
	const bool down = t.land >= 0.0f;
	const float head = down ? std::min(age, t.land) : age;
	const float span = head - std::max(age - t.len, 0.0f);
	if (span <= 0.0f || t.width <= 0.0f || alpha <= 0.0f) {
		return;
	}
	Vector3 at = down ? Vector3(t.x, t.y, t.z) : Vector3(p.pos_x[s], p.pos_y[s], p.pos_z[s]);
	Vector3 vel = down ? Vector3(t.vx, t.vy, t.vz) : Vector3(p.vel_x[s], p.vel_y[s], p.vel_z[s]);
	const float rise = down ? t.rise : p.rise[s];
	const float drag = down ? t.drag : p.drag[s];
	const int parts = std::clamp(static_cast<int>(std::ceil(span / t.len * static_cast<float>(TAIL_PARTS) - 0.01f)), 1, TAIL_PARTS);
	const float h = span / static_cast<float>(parts);
	const float keep = std::exp(drag * h);
	float left = 1.0f - (age - head) / t.len; // of the streak: 1 at the card, 0 at its end
	for (int i = 0; i < parts; ++i) {
		const Vector3 was = vel * keep - Vector3(0.0f, rise * h, 0.0f);
		const Vector3 from = at - (vel + was) * (0.5f * h);
		const float then = std::max(left - h / t.len, 0.0f);
		const Vector3 along = at - from, mid = (at + from) * 0.5f;
		const size_t o = p.tails.size();
		p.tails.resize(o + STRIDE, 0.0f);
		float *q = p.tails.data() + o;
		q[0] = static_cast<float>(along.x); // the basis' x: along it; y: only how wide (fx_tail.gdshader turns it to the eye)
		q[4] = static_cast<float>(along.y);
		q[8] = static_cast<float>(along.z);
		q[5] = t.width;
		q[10] = 1.0f;
		q[3] = static_cast<float>(mid.x);
		q[7] = static_cast<float>(mid.y);
		q[11] = static_cast<float>(mid.z);
		q[12] = t.r;
		q[13] = t.g;
		q[14] = t.b;
		q[15] = t.a * alpha;
		q[16] = then;
		q[17] = left;
		at = from;
		vel = was;
		left = then;
	}
}

// Every pool's streaks in one MultiMesh of `capacity` pieces, once all pools have stepped. How many there are.
int SpriteFxNative::draw_tails(const RID &mm_rid, int capacity) {
	const int64_t whole = static_cast<int64_t>(std::max(capacity, 1)) * STRIDE;
	int64_t used = 0;
	for (const Pool &p : pools_) {
		if (p.tails.empty() || used >= whole) {
			continue;
		}
		if (tail_buffer_.size() != whole) {
			tail_buffer_.resize(whole);
			tail_buffer_.fill(0.0f);
		}
		const int64_t some = std::min(static_cast<int64_t>(p.tails.size()), whole - used);
		std::memcpy(tail_buffer_.ptrw() + used, p.tails.data(), static_cast<size_t>(some) * sizeof(float));
		used += some;
	}
	if (used > 0 && mm_rid.is_valid()) {
		RenderingServer::get_singleton()->multimesh_set_buffer(mm_rid, tail_buffer_);
	}
	return static_cast<int>(used / STRIDE);
}

// Makes a pool one of a blast's wave: its puffs come from send_wave alone. `look`: scale at first, seconds to full
// size, growth a second, seconds of shrinking at the end, scale at the end, fade-in, fade-out, frames a second.
void SpriteFxNative::pool_wave(int pool_id, const PackedFloat32Array &look, const Color &color, bool turn) {
	if (pool_id < 0 || pool_id >= static_cast<int>(pools_.size()) || look.size() < 8) {
		return;
	}
	Pool &p = pools_[static_cast<size_t>(pool_id)];
	p.wave = true;
	WaveLook &l = p.look;
	const float *v = look.ptr();
	l.first = v[0];
	l.grow_in = v[1];
	l.growth = v[2];
	l.shrink_out = v[3];
	l.last = v[4];
	l.fade_in = v[5];
	l.fade_out = v[6];
	l.fps = v[7];
	l.r = color.r;
	l.g = color.g;
	l.b = color.b;
	l.a = color.a;
	l.turn = turn;
}

// The unseen projectiles a blast sends out, each to a point of the disc round `at`, and the puff each leaves there,
// at the tick it arrives. `row`: how many, radius, speed, its deviation, acceleration (tiles and ticks), how far
// projectile and puff go together (below 0: the puff stands), its deviation, copies, their offset, their speed away,
// the puff's own ticks (one round of its frames), scale deviation, height. `widths`: a puff's, for each of `pools`.
// Round on the ground: the prototypes' speed_modifier (0.707 north and south) is Factorio's slanted view, and ours is real.
int SpriteFxNative::send_wave(const PackedInt32Array &pools, const PackedFloat32Array &row, const PackedFloat32Array &widths, const Vector3 &at) {
	if (pools.is_empty() || widths.size() < pools.size() || row.size() < 13) {
		return 0;
	}
	constexpr float TICK = 1.0f / 60.0f;
	const float *v = row.ptr();
	int made = 0;
	for (int i = 0; i < static_cast<int>(v[0]); ++i) {
		const float turn = rnd() * 6.2831853f;
		const float ox = std::cos(turn), oz = std::sin(turn);
		const float reach = std::sqrt(rnd()) * v[1];
		const float speed = std::max(v[2] + (rnd() - 0.5f) * v[3], 0.01f);
		const float arrive = v[4] > 0.0f ? (std::sqrt(speed * speed + 2.0f * v[4] * reach) - speed) / v[4] : reach / speed;
		const float further = v[5] < 0.0f ? 0.0f : std::max(v[5] + (rnd() - 0.5f) * v[6] - reach, 0.0f);
		const float once = std::max(v[10], 1.0f);
		// (cycle_while_moving: its frames go round until it stops, and the round it is in plays out.)
		const float life = std::ceil(std::max(further / speed, 1.0f) / once) * once;
		for (int c = 0; c < std::max(static_cast<int>(v[7]), 1); ++c) {
			const int k = std::min(static_cast<int>(rnd() * static_cast<float>(pools.size())), static_cast<int>(pools.size()) - 1);
			if (pools[k] < 0 || pools[k] >= static_cast<int>(pools_.size())) {
				continue;
			}
			Pool &p = pools_[static_cast<size_t>(pools[k])];
			if (!p.wave || static_cast<int>(p.puffs.size()) >= p.capacity) {
				continue;
			}
			Puff q;
			const float px = (rnd() * 2.0f - 1.0f) * v[8], pz = (rnd() * 2.0f - 1.0f) * v[8];
			q.x = at.x + ox * reach + px;
			q.y = at.y + v[12];
			q.z = at.z + oz * reach + pz;
			const float per = 1.0f / TICK;
			q.vx = ox * speed * per;
			q.vz = oz * speed * per;
			q.moves = further / speed * TICK;
			if (v[9] > 0.0f) { // speed_from_center: away from the middle of its handful, as long as it lasts
				const float far = std::max(std::sqrt(px * px + pz * pz), 0.001f);
				q.vx = px / far * v[9] * per;
				q.vz = pz / far * v[9] * per;
				q.moves = life * TICK;
			}
			q.age = -arrive * TICK;
			q.life = life * TICK;
			q.size = widths[k] * std::max(dev(1.0f, v[11]), 0.1f);
			q.frame = v[9] > 0.0f ? std::floor(rnd() * p.frames_f) : 0.0f;
			q.ox = ox;
			q.oz = oz;
			p.puffs.push_back(q);
			made += 1;
		}
	}
	return made;
}

void SpriteFxNative::set_view(const Vector3 &right, const Vector3 &up, const Vector3 &back) {
	right_ = right;
	up_ = up;
	back_ = back;
}

int SpriteFxNative::step_wave(Pool &p, float delta, const RID &mm_rid) {
	if (p.puffs.empty()) {
		p.shown = 0;
		return 0;
	}
	order_.clear();
	size_t i = 0;
	while (i < p.puffs.size()) {
		Puff &q = p.puffs[i];
		q.age += delta;
		if (q.age >= q.life) {
			q = p.puffs.back();
			p.puffs.pop_back();
			continue;
		}
		if (q.age >= 0.0f) {
			const float t = std::min(q.age, q.moves);
			// The farthest first, as they lie over one another.
			order_.emplace_back((q.x + q.vx * t) * back_.x + (q.z + q.vz * t) * back_.z, static_cast<int32_t>(i));
		}
		i += 1;
	}
	std::sort(order_.begin(), order_.end());
	const WaveLook &l = p.look;
	float *buf = p.buffer.ptrw();
	int o = 0;
	for (const auto &e : order_) {
		const Puff &q = p.puffs[static_cast<size_t>(e.second)];
		const float t = std::min(q.age, q.moves);
		const float left = q.life - q.age;
		float scale = 1.0f + l.growth * q.age;
		if (l.grow_in > 0.0f && q.age < l.grow_in) {
			scale *= l.first + (1.0f - l.first) * q.age / l.grow_in;
		} else if (l.grow_in <= 0.0f) {
			scale = l.first + l.growth * q.age;
		}
		if (l.shrink_out > 0.0f && left < l.shrink_out) {
			scale *= l.last + (1.0f - l.last) * left / l.shrink_out;
		}
		const float w = q.size * std::max(scale, 0.0f);
		float a = l.a;
		if (l.fade_in > 0.0f) {
			a *= std::min(q.age / l.fade_in, 1.0f);
		}
		if (l.fade_out > 0.0f) {
			a *= std::min(left / l.fade_out, 1.0f);
		}
		buf[o] = w;
		buf[o + 3] = q.x + q.vx * t;
		buf[o + 5] = w * p.aspect;
		buf[o + 7] = q.y;
		buf[o + 11] = q.z + q.vz * t;
		buf[o + 12] = l.r;
		buf[o + 13] = l.g;
		buf[o + 14] = l.b;
		buf[o + 15] = a;
		buf[o + 16] = std::fmod(q.frame + q.age * l.fps, p.frames_f);
		// Its lower side outward on the screen, as Factorio's ring has them.
		buf[o + 18] = l.turn ? std::atan2(q.ox * right_.x + q.oz * right_.z, -(q.ox * up_.x + q.oz * up_.z)) : 0.0f;
		o += STRIDE;
	}
	p.shown = static_cast<int>(order_.size());
	if (p.shown > 0 && mm_rid.is_valid()) {
		RenderingServer::get_singleton()->multimesh_set_buffer(mm_rid, p.buffer);
	}
	return p.shown;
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
	if (!p.tail.empty()) {
		p.tail[static_cast<size_t>(s)] = Tail();
	}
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
	if (p.wave) {
		return step_wave(p, delta, mm_rid);
	}
	if (held && fx_opt && !p.dirty) {
		return p.shown;
	}
	p.tails.clear();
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
		if (age < 0.0f) { // thrown a little later (throw_bits): not there yet
			buf[o] = 0.0f;
			buf[o + 3] = p.pos_x[s];
			buf[o + 5] = 0.0f;
			buf[o + 7] = p.pos_y[s];
			buf[o + 11] = p.pos_z[s];
			buf[o + 12] = 0.0f;
			buf[o + 13] = 0.0f;
			buf[o + 14] = 0.0f;
			buf[o + 15] = 0.0f;
			buf[o + 16] = 0.0f;
			buf[o + 18] = 0.0f;
			i += 1;
			o += STRIDE;
			continue;
		}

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
				if (p.strip > 0.0f && py <= GROUND_Y && vy <= 0.0f && p.fps[s] >= 0.0f) {
					py = GROUND_Y;
					float first = std::floor(p.frame[s] / p.strip) * p.strip;
					p.frame[s] = first + std::fmod(p.frame[s] - first + age * p.fps[s], p.strip);
					p.fps[s] = -1.0f; // lies there: its frame stays
					if (!p.tail.empty()) {
						Tail &t = p.tail[static_cast<size_t>(s)];
						t.land = age;
						t.x = px;
						t.y = py;
						t.z = pz;
						t.vx = vx;
						t.vy = vy;
						t.vz = vz;
						t.rise = p.rise[s];
						t.drag = p.drag[s];
					}
					p.rise[s] = 0.0f;
					p.drag[s] = std::max(p.ground_drag, 0.0f);
					p.vel_y[s] = 0.0f;
					if (p.ground_drag < 0.0f) {
						p.vel_x[s] = 0.0f;
						p.vel_z[s] = 0.0f;
					}
				}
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
		if (p.strip > 0.0f) {
			float first = std::floor(p.frame[s] / p.strip) * p.strip;
			frame_val = first + std::fmod(p.frame[s] - first + age * std::max(p.fps[s], 0.0f), p.strip);
		} else if (cyclic) {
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
		if (!p.tail.empty() && p.tail[static_cast<size_t>(s)].len > 0.0f) {
			add_tail(p, s, age, p.col_a[s] > 0.0f ? a / p.col_a[s] : 0.0f);
		}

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
		total += static_cast<int>(p.active_slots.size() + p.puffs.size());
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
		p.puffs.clear();
		p.tails.clear();
		p.cursor = 0;
		p.shown = 0;
		p.dirty = false;
	}
}

void SpriteFxNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("add_pool", "capacity", "aspect", "frames", "cyclic", "flat", "fade_in", "fade_out"), &SpriteFxNative::add_pool);
	ClassDB::bind_method(D_METHOD("begin_frame", "bits"), &SpriteFxNative::begin_frame);
	ClassDB::bind_method(D_METHOD("throw_bits", "pools", "rows", "at", "share", "tails"), &SpriteFxNative::throw_bits, DEFVAL(PackedFloat32Array()));
	ClassDB::bind_method(D_METHOD("draw_tails", "mm_rid", "capacity"), &SpriteFxNative::draw_tails);
	ClassDB::bind_method(D_METHOD("tail_buffer"), &SpriteFxNative::tail_buffer);
	ClassDB::bind_method(D_METHOD("pool_wave", "pool_id", "look", "color", "turn"), &SpriteFxNative::pool_wave);
	ClassDB::bind_method(D_METHOD("send_wave", "pools", "row", "widths", "at"), &SpriteFxNative::send_wave);
	ClassDB::bind_method(D_METHOD("set_view", "right", "up", "back"), &SpriteFxNative::set_view);
	ClassDB::bind_method(D_METHOD("pool_lands", "pool_id", "strip", "ground_drag"), &SpriteFxNative::pool_lands);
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
