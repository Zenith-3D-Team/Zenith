#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// CollectorArmsNative: the asteroid collectors' arms of world/collectors.gd: what each arm does (goes for a chunk,
// grabs it, pulls it in), the curve its chain of links hangs along, and the transforms of all their parts, written into
// the parts' MultiMeshes. One step_groups() a frame moves and places every arm near the player.
//
// Owner: world/collectors.gd, one a world (the game's, the menu backdrop's). Main thread only: it reads the asteroid
// chunks' dictionaries (ui_model.gd) and moves nodes. Nothing here outlives reset() but the MultiMeshes it was handed.
//
// The first arm's parts are the model's own, one MultiMesh a part and world chunk (anim.gd's Group, here a
// CollectorPartsNative). Better collectors' further arms are drawn from one MultiMesh a part (add_extra()).
// An arm that stood still since a part was last written costs that part one comparison.

#include <godot_cpp/classes/mesh_instance3d.hpp>
#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

// One moving part of the first arms of the collectors in a world chunk: anim.gd's Group, as the arms need it.
class CollectorPartsNative : public RefCounted {
	GDCLASS(CollectorPartsNative, RefCounted)
	friend class CollectorArmsNative;

protected:
	static void _bind_methods();

private:
	Ref<MultiMesh> mm_;
	Array drawn_; // Group.drawn, shared: chunk_view.gd copies it when it changes a model's level
	int slot_ = -1;
	int extra_ = -1;
	Transform3D pivot_;
	Transform3D pivot_inv_;
	std::vector<int64_t> units_;
	std::vector<Transform3D> bases_;
	std::vector<Color> customs_;
	std::vector<Transform3D> shown_;
	std::vector<uint64_t> seen_; // Arm.moved when the instance was last worked out (0: never)
	std::vector<int> at_; // the collectors' places in CollectorArmsNative, looked up again when `rev_` is old
	uint64_t rev_ = 0;
	const void *owner_ = nullptr;
	PackedFloat32Array buf_;
	bool whole_ = false; // its buffer is 12 floats of transform and 4 of custom data: written at once

public:
	void setup(const Ref<MultiMesh> &p_mm, const Array &p_drawn, int p_slot, int p_extra, const Transform3D &p_pivot,
			const PackedInt64Array &p_units, const Array &p_bases, const PackedColorArray &p_customs);
};

class CollectorArmsNative : public RefCounted {
	GDCLASS(CollectorArmsNative, RefCounted)

public:
	enum State {
		IDLE = 0,
		REACH = 1,
		BACK = 2,
	};
	// What step_groups() reports.
	enum Event {
		NEW_ARM = 0, // wants a node for the chunk it holds (set_held)
		SET_OUT = 1,
		GRABBED = 2,
		BROUGHT = 3,
	};

protected:
	static void _bind_methods();

private:
	static constexpr int ARC_STEPS = 32; // the curve's length is measured in this many pieces

	struct Arm {
		int state = IDLE;
		Vector3 head; // world
		double open = 0.0; // fingers, 0 closed to 1 open
		Vector3 tangent; // the head's heading (world), as last placed
		Vector3 held_tangent; // and before this frame's step: the held chunk hangs by it
		bool has_target = false;
		Dictionary target; // the chunk (ui_model.gd asteroid_chunks) it reaches for
		bool has_fixed = false; // a caught chunk's place from `g` it turns to
		Vector2 fixed_at;
		String fixed_name;
		double fixed_phase = 0.0;
		String carry; // the chunk's name while it holds one
		double carry_at = 0.0;
		double carry_phase = 0.0;
		Vector2 carry_from;
		Vector2 carry_vel;
		uint64_t held = 0; // its MeshInstance3D
		bool held_shown = false;
		// The curve (model space), and what it was worked out from.
		uint64_t moved = 0; // a new number each time it changes
		Transform3D key_base;
		Vector3 key_head;
		double key_open = -1.0;
		Vector3 p_head, p_c1, p_c2, p_tangent;
		double p_len = 0.0; // from the intake to the head, straight
		float p_way[ARC_STEPS + 1] = {}; // and along the curve up to each step of it
	};

	struct Collector {
		int64_t unit = 0;
		bool used = false;
		int arms = 1;
		double speed = 12.0; // tiles a second
		bool moving = true;
		bool folded = false;
		bool known = false;
		std::vector<int> filters; // places in names_
		Transform3D base;
		int64_t frame = -1;
		std::vector<Arm> list;
	};

	struct Rock {
		int name = 0;
		Vector2 at;
		Vector2 vel;
		bool taken = false; // held or claimed
	};

	struct ExtraItem {
		int collector = 0;
		int arm = 0;
		Color custom;
		bool operator!=(const ExtraItem &o) const { return collector != o.collector || arm != o.arm || custom != o.custom; }
	};

	struct Extra {
		Ref<MultiMesh> mm;
		int slot = -1;
		Transform3D pivot;
		Transform3D pivot_inv;
		std::vector<ExtraItem> next; // told this frame, drawn from the next one
		std::vector<ExtraItem> shown;
		std::vector<uint64_t> seen;
		std::vector<Transform3D> xforms;
		PackedFloat32Array buf;
	};

	bool cache_on_ = true;
	float chunk_height_ = 0.0f;
	std::vector<Collector> collectors_;
	std::vector<int> free_;
	std::unordered_map<int64_t, int> by_unit_;
	uint64_t rev_ = 1; // counts up as collectors come and go
	uint64_t moves_ = 0;
	std::vector<Extra> extras_;
	int64_t extra_frame_ = -1;
	std::vector<String> names_;

	Array chunks_; // ui_model.gd's list, the same Array
	std::vector<Rock> rocks_;
	bool rocks_stale_ = true;
	int64_t rocks_msec_ = -1;
	int64_t list_msec_ = 0; // when the list before this one came
	double time_ = 0.0;
	int64_t now_msec_ = 0;

	std::vector<int> stepped_; // collectors moved by the last step_groups()
	PackedInt64Array events_; // unit, arm, Event
	PackedVector3Array events_at_;

	Vector3 up_there(const Vector2 &v) const { return Vector3(v.x, chunk_height_, v.y); }
	int name_id(const String &p_name);
	Collector &collector(int64_t p_unit, int *r_at = nullptr);
	const Arm *arm_of(int64_t p_unit, int p_arm) const;
	double since_chunks() const;
	void read_rocks();
	void tell(const Collector &c, int p_arm, Event p_event, const Vector3 &p_at);
	void step(Collector &c, double p_delta, const Dictionary &p_working);
	void pick(Collector &c, int p_arm, const Vector3 &p_rest);
	Vector3 goal_of(const Arm &a) const;
	void grab(Arm &a, const Vector3 &p_at);
	void unhold(Arm &a);
	double hide_near(const String &p_name, const Vector2 &p_at);
	void pose(const Collector &c, Arm &a);
	static Transform3D part_xform(const Arm &a, int p_slot, const Transform3D &p_pivot, const Transform3D &p_pivot_inv);
	void place(CollectorPartsNative &g);
	void flush_extras();
	void remove(int p_at);

public:
	void set_cache(bool p_on) { cache_on_ = p_on; }
	void set_chunk_height(double p_height) { chunk_height_ = static_cast<float>(p_height); }
	int add_extra(const Ref<MultiMesh> &p_mm, int p_slot, const Transform3D &p_pivot);
	void set_collector(int64_t p_unit, int p_arms, double p_speed, bool p_moving, bool p_folded, const PackedStringArray &p_filters);
	PackedInt64Array forget_others(const PackedInt64Array &p_units);
	void caught(int64_t p_unit, const String &p_name, const Vector2 &p_at);
	void set_chunks(const Array &p_list, int64_t p_msec);
	void chunks_changed(const Array &p_list, int64_t p_msec);
	void set_clock(double p_time, int64_t p_msec);
	Array step_groups(const Array &p_groups, double p_delta, int64_t p_frame, const Dictionary &p_working);
	Array advance(int64_t p_unit, const Transform3D &p_base, double p_delta, int64_t p_frame, const Dictionary &p_working);
	void set_held(int64_t p_unit, int p_arm, MeshInstance3D *p_node);
	void place_held(const Dictionary &p_meshes, const Vector3 &p_axis, double p_scale);
	void idle(int64_t p_frame);
	void reset();
	int arm_count(int64_t p_unit) const;
	int arm_state(int64_t p_unit, int p_arm) const;
	String arm_carry(int64_t p_unit, int p_arm) const;
	Vector3 arm_head(int64_t p_unit, int p_arm) const;
	Transform3D arm_part(int64_t p_unit, int p_arm, int p_slot, const Transform3D &p_pivot) const;
};

} // namespace godot

VARIANT_ENUM_CAST(godot::CollectorArmsNative::State);
VARIANT_ENUM_CAST(godot::CollectorArmsNative::Event);
