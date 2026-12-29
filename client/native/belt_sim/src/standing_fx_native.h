#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// The standing effects of things that don't work (Factorio's stateless_visualisation: an oil field's pool and smoke, a
// geyser's gas, a chimney's smoke, the fires beside lava) for standing_fx.gd: which cards stand where. A card's
// motion is all in its shader (standing_fx.gdshader), so nothing here runs a frame; only a chunk that changed is laid
// out again, and only the draw groups it touches are packed again.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>

#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

class StandingFxNative : public RefCounted {
	GDCLASS(StandingFxNative, RefCounted)

public:
	// Floats of an instance in a MultiMesh buffer: the transform alone.
	static constexpr int STRIDE = 12;
	// Instances of one group at most.
	static constexpr int MOST = 4096;

	// Everything forgotten: another game, or another list of effects.
	void clear();
	// Every chunk forgotten, the effects kept: another surface.
	void clear_chunks();

	// One effect of a kind (a prototype) in one of its variations. groups: the draw groups of its layers, one list for each
	// variation of its picture with -1 between. params, 20 floats: count from and to; offset x, y, z from and to (tiles; y
	// south); scale from and to; speed x, y, z from and to (tiles a second); period and tick offset (s); 1 when it lies on
	// the ground; 1 when its offsets don't count (a model's own mouth is known). positions: x, y pairs, one is picked.
	// parent: the card it goes with (a flame's smoke), -1 for none. Returns its number, -1 for bad arguments.
	int add_card(int p_kind, int p_variation, const PackedInt32Array &p_groups, const PackedFloat32Array &p_params,
			const PackedFloat32Array &p_positions, int p_parent);
	// Every variation counts, also one without a card (some chimneys don't smoke).
	void set_variations(int p_kind, int p_count);

	// What stands in a chunk: kinds, and x, z, height of what stands, height of what lies, for each. Its variation comes from its place.
	void set_chunk(int p_cx, int p_cy, const PackedInt32Array &p_kinds, const PackedFloat32Array &p_places);
	void drop_chunk(int p_cx, int p_cy);
	bool has_chunk(int p_cx, int p_cy) const;

	// The middle of the view: a group with more than MOST cards draws the nearest ones, and is packed again as this moves.
	void set_focus(float p_x, float p_z);
	// The groups whose cards changed since the last call.
	PackedInt32Array take_changed();
	// A group's cards as a MultiMesh buffer (STRIDE floats each).
	PackedFloat32Array build(int p_group);
	// How far from the focus the last build of a full group still has every card (tiles); 0: it wasn't full.
	float kept_reach(int p_group) const;
	int card_count() const { return static_cast<int>(cards_.size()); }

	// A chunk's decoratives ([id, x, y, amount, ...]) by `ids`: [place in ids, x, y, ...] of those among them.
	PackedInt32Array decor_hits(const Array &p_list, const PackedInt32Array &p_ids) const;

protected:
	static void _bind_methods();

private:
	struct Card {
		int32_t variation = 0;
		std::vector<std::vector<int32_t>> pictures; // variation of the picture -> its layers' groups
		float p[20] = {};
		std::vector<float> positions;
		int32_t parent = -1;
	};
	struct Kind {
		int32_t variations = 1;
		std::vector<int32_t> cards; // without a parent
	};
	struct Row {
		int32_t group = 0;
		float v[STRIDE] = {};
		bool operator==(const Row &p_other) const;
	};
	struct Place {
		float x = 0.0f, z = 0.0f, stands = 0.0f, lies = 0.0f;
	};

	std::vector<Card> cards_;
	std::vector<std::vector<int32_t>> children_;
	std::unordered_map<int32_t, Kind> kinds_;
	std::unordered_map<int64_t, std::vector<Row>> chunks_; // each sorted by group
	std::vector<uint8_t> changed_; // by group
	std::vector<float> full_; // by group: 0, or how far the nearest card left out is when it had more than MOST
	float focus_x_ = 0.0f, focus_z_ = 0.0f;
	float cut_x_ = 0.0f, cut_z_ = 0.0f; // the focus the full groups were cut for

	void mark(const std::vector<Row> &p_rows);
	void lay(int32_t p_card, const Place &p_at, float p_ox, float p_oy, float p_oz, float p_phase, uint32_t p_seed, std::vector<Row> &r_rows) const;
};

} // namespace godot
