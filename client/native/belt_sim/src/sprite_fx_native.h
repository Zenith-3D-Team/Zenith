#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// SpriteFxNative: SoA C++ particle pool engine for scripts/fx/sprite_fx.gd.
// Owns particle state (pos, vel, age, life, sizes, spin, color, frame, physics),
// advances physics/fades/frames, packs the 20-float MultiMesh buffer, and uploads
// directly via RenderingServer::multimesh_set_buffer.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/rid.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <deque>
#include <utility>
#include <vector>

namespace godot {

class SpriteFxNative : public RefCounted {
	GDCLASS(SpriteFxNative, RefCounted)

public:
	static constexpr int STRIDE = 20;
	static constexpr float GROUND_Y = 0.03f; // where a pool_lands card lies
	static constexpr int TAIL_ROW = 7; // floats of a row of throw_bits' tails: ticks, deviation, width in tiles, r, g, b, a
	static constexpr int TAIL_PARTS = 4; // straight pieces a whole tail is drawn in

	enum VecField {
		VEC_POS = 0,
		VEC_VEL = 1,
	};

	enum FloatField {
		FIELD_AGE = 0,
		FIELD_LIFE = 1,
		FIELD_SIZE0 = 2,
		FIELD_SIZE1 = 3,
		FIELD_SPIN = 4,
		FIELD_SPIN_RATE = 5,
		FIELD_FRAME = 6,
		FIELD_FPS = 7,
		FIELD_RISE = 8,
		FIELD_DRAG = 9,
		FIELD_ANGLE = 10,
	};

	// One row of throw_bits, as weapon_fx.gd lays it out (floats). BIT_OFFSETS pairs follow BIT_NOFF.
	enum BitField {
		BIT_POOL = 0, // the first of its pools in `pools`
		BIT_NPOOLS,
		BIT_COUNT,
		BIT_COUNT_DEV,
		BIT_CHANCE,
		BIT_WIDTH,
		BIT_LIFE,
		BIT_R,
		BIT_G,
		BIT_B,
		BIT_A,
		BIT_GRAVITY,
		BIT_DRAG,
		BIT_HEIGHT,
		BIT_HEIGHT_DEV,
		BIT_UP,
		BIT_UP_DEV,
		BIT_AWAY,
		BIT_AWAY_DEV,
		BIT_FPS,
		BIT_FPS_DEV,
		BIT_OVER, // seconds they are spread over
		BIT_X0,
		BIT_Y0,
		BIT_X1,
		BIT_Y1,
		BIT_NOFF,
		BIT_OFFSETS,
		BIT_ROW = BIT_OFFSETS + 16
	};

private:
	// How a wave's puffs grow, shrink, fade and turn: seconds and shares of `size`.
	struct WaveLook {
		float first = 1.0f, grow_in = 0.0f, growth = 0.0f, shrink_out = 0.0f, last = 1.0f;
		float fade_in = 0.0f, fade_out = 0.0f, fps = 15.0f;
		float r = 1.0f, g = 1.0f, b = 1.0f, a = 1.0f;
		bool turn = false;
	};
	struct Puff {
		float x, y, z; // where it appears
		float vx, vz; // tiles a second while it moves
		float age, moves, life; // age below 0: not there yet
		float size, frame;
		float ox, oz; // outward
	};
	// The streak behind a thrown card: the way it came in its last `len` seconds. Once it has come down (`land`, its age
	// then) that way ends where it hit the ground, so the streak shortens until it is gone.
	struct Tail {
		float len = 0.0f, width = 0.0f; // seconds, tiles; 0: none
		float r = 1.0f, g = 1.0f, b = 1.0f, a = 1.0f;
		float land = -1.0f;
		float x = 0.0f, y = 0.0f, z = 0.0f, vx = 0.0f, vy = 0.0f, vz = 0.0f, rise = 0.0f, drag = 0.0f; // as it hit
	};
	struct Pool {
		int capacity = 64;
		float aspect = 1.0f;
		int frames = 1;
		float frames_f = 1.0f;
		float max_frame = 0.0f;
		bool cyclic = false;
		bool flat = false;
		float fade_in_cut = -1.0f;
		float inv_fade_in = 0.0f;
		float fade_out_start = 2.0f;
		float inv_fade_out = 0.0f;
		float strip = 0.0f; // frames to a variation when its cards land (pool_lands), else 0
		float ground_drag = 0.0f;
		int thrown = 0; // cards throw_bits made this frame
		bool wave = false; // drawn from `puffs` alone (pool_wave)
		WaveLook look;
		std::vector<Puff> puffs;
		std::vector<Tail> tail; // a slot's (pool_lands)
		std::vector<float> tails; // what of them is drawn, STRIDE floats a piece
		int cursor = 0;
		int shown = 0;
		bool dirty = false;

		// SoA per-slot arrays (size = capacity).
		std::vector<float> pos_x, pos_y, pos_z;
		std::vector<float> vel_x, vel_y, vel_z;
		std::vector<float> age, life;
		std::vector<float> size0, size1;
		std::vector<float> spin, spin_rate;
		std::vector<float> col_r, col_g, col_b, col_a;
		std::vector<float> frame, fps;
		std::vector<float> rise, drag, angle;
		std::vector<uint32_t> gen;
		std::vector<int32_t> active_pos;

		std::vector<int32_t> active_slots;
		std::vector<int32_t> free_slots;
		std::deque<std::pair<int32_t, uint32_t>> fifo;
		PackedFloat32Array buffer;
	};

	std::vector<Pool> pools_;

	int bits_left_ = 0; // throw_bits' cards this frame
	uint32_t rng_ = 2463534242u;
	Vector3 right_ = Vector3(1, 0, 0), up_ = Vector3(0, 1, 0), back_ = Vector3(0, 0, 1);
	std::vector<std::pair<float, int32_t>> order_;
	PackedFloat32Array tail_buffer_;

	float rnd() { // 0 up to 1
		rng_ ^= rng_ << 13;
		rng_ ^= rng_ >> 17;
		rng_ ^= rng_ << 5;
		return static_cast<float>(rng_ >> 8) * (1.0f / 16777216.0f);
	}
	float dev(float middle, float by) { return middle + (rnd() * 2.0f - 1.0f) * by; }
	int step_wave(Pool &p, float delta, const RID &mm_rid);
	static void add_tail(Pool &p, int32_t s, float age, float alpha);

	bool resolve_slot(int pool_id, int64_t handle, Pool *&out_pool, int32_t &out_slot) const;

protected:
	static void _bind_methods();

public:
	int add_pool(int capacity, float aspect, int frames, bool cyclic, bool flat, float fade_in, float fade_out);
	int64_t emit(int pool_id, const Vector3 &pos, float width, float life, const Color &color, float init_frame, bool fx_opt);
	void pool_lands(int pool_id, int strip, float ground_drag);
	bool kill(int pool_id, int64_t handle);
	void begin_frame(int bits);
	int throw_bits(const PackedInt32Array &pools, const PackedFloat32Array &rows, const Vector3 &at, float share,
			const PackedFloat32Array &tails = PackedFloat32Array());
	int draw_tails(const RID &mm_rid, int capacity);
	PackedFloat32Array tail_buffer() const { return tail_buffer_; }
	void pool_wave(int pool_id, const PackedFloat32Array &look, const Color &color, bool turn);
	int send_wave(const PackedInt32Array &pools, const PackedFloat32Array &row, const PackedFloat32Array &widths, const Vector3 &at);
	void set_view(const Vector3 &right, const Vector3 &up, const Vector3 &back);
	int step_pool(int pool_id, float delta, const RID &mm_rid, bool held, bool fx_opt);

	void set_v3(int pool_id, int64_t handle, int field, const Vector3 &val);
	Vector3 get_v3(int pool_id, int64_t handle, int field, const Vector3 &fallback) const;
	void set_col(int pool_id, int64_t handle, const Color &val);
	Color get_col(int pool_id, int64_t handle, const Color &fallback) const;
	void set_f(int pool_id, int64_t handle, int field, float val);
	float get_f(int pool_id, int64_t handle, int field, float fallback) const;

	int pool_count(int pool_id) const;
	PackedFloat32Array pool_buffer(int pool_id) const;
	int count() const;
	void clear();
};

} // namespace godot
