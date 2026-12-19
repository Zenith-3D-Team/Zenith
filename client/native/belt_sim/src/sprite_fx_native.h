#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// SpriteFxNative: SoA C++ particle pool engine for scripts/fx/sprite_fx.gd.
// Owns particle state (pos, vel, age, life, sizes, spin, color, frame, physics),
// advances physics/fades/frames, packs the 20-float MultiMesh buffer, and uploads
// directly via RenderingServer::multimesh_set_buffer.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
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

private:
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

	bool resolve_slot(int pool_id, int64_t handle, Pool *&out_pool, int32_t &out_slot) const;

protected:
	static void _bind_methods();

public:
	int add_pool(int capacity, float aspect, int frames, bool cyclic, bool flat, float fade_in, float fade_out);
	int64_t emit(int pool_id, const Vector3 &pos, float width, float life, const Color &color, float init_frame, bool fx_opt);
	bool kill(int pool_id, int64_t handle);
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
