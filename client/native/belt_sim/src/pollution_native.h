#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// pollution.gd's pollution levels (lt-main-trim): every chunk's raw pollution, the level it is heading for (target:
// dying, smog) and the level shown, kept here (no GDScript Dictionary in between); the bridge's `pol` / `pols` and
// chart pollution applied to them, the new tree damage threshold, the live square cleared, the cache trimmed, the
// disk cache's bytes, a surface's snapshot, sample_at, the per-frame easing and the write into the 128 x 128 RGBA8
// texture with the far 256 x 256 R8 grid and the blurred aloft smog canopy. A straight port of the GDScript
// (deleted): the maps keep a Dictionary's insertion order (godot::HashMap, as the engine's Dictionary), changed in
// the same order, and the same float maths (doubles where GDScript has floats, float32 where it stores into a
// Vector2, a Color or a PackedFloat32Array), so the texture is the same byte for byte.

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/templates/hash_map.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <vector>

namespace godot {

class PollutionNative : public RefCounted {
	GDCLASS(PollutionNative, RefCounted)

	HashMap<Vector2i, double> raw_;
	HashMap<Vector2i, Vector2> target_;
	HashMap<Vector2i, Vector2> shown_;
	std::vector<float> local_grid_;
	std::vector<float> blur_tmp_;

	int put_loaded(const Vector2i &c, double p, double damage);

public:
	// pollution.gd's constants (SIZE, FAR_SIZE, FAR_CELL_CHUNKS, ALOFT_RADIUS, BARE, SMOG_FROM, SMOG_FULL).
	static constexpr int SIZE = 128;
	static constexpr int FAR_SIZE = 256;
	static constexpr int FAR_CELL_CHUNKS = 4;
	static constexpr int ALOFT_RADIUS = 2;
	static constexpr double BARE = 15.0;
	static constexpr double SMOG_FROM = 40.0;
	static constexpr double SMOG_FULL = 4000.0;

	// What a change asks of pollution.gd: REDRAW_NOW a new chunk shown (redraw, write at once), EASING levels to ease,
	// DIRTY the disk cache to write.
	enum { REDRAW_NOW = 1, EASING = 2, DIRTY = 4 };

	// (dying, smog), each 0 to 1, for `p` pollution on a map whose trees take damage from `damage`.
	static Vector2 levels(double p, double damage);

	// One chunk's pollution (pollution.gd's _set_chunk_level). Returns the flags above.
	int set_chunk(const Vector2i &c, double p, double damage);
	// `pol` with the cache off: raw and targets replaced by the w x w square at (cx, cy).
	int replace_live(int cx, int cy, int w, const Array &values, double damage);
	// `pol` with the cache on: each chunk of the square through set_chunk.
	int live_square(int cx, int cy, int w, const Array &values, double damage);
	// `pols`: (x, y, p) triples, chunks inside `live` skipped.
	int sparse(const Array &triples, const Rect2i &live, double damage);
	// A new tree damage threshold: every raw chunk's target again.
	int relevel(double damage);
	// `pol` with w 0: targets in the live square (when there is one) or round the focus dropped. True if any.
	bool clear_rects(const Rect2i &live, bool has_live, const Rect2i &focus);
	// Over `max_chunks` targets: the farthest from `focus` dropped (GDScript's sort_custom order for ties).
	void trim(int max_chunks, const Vector2i &focus);
	void clear_levels();

	// The disk cache's entries (s32 x, s32 y, float p; little-endian), in the raw chunks' order.
	PackedByteArray raw_bytes() const;
	// `count` such entries loaded (shown at once). Returns how many were kept.
	int load_bytes(const PackedByteArray &buf, int count, double damage);
	// A surface's raw chunks kept while another is shown: (x, y, p) a chunk, and put back.
	PackedFloat64Array raw_snapshot() const;
	void restore_raw(const PackedFloat64Array &snap, double damage);

	int raw_count() const { return (int)raw_.size(); }
	int target_count() const { return (int)target_.size(); }
	int shown_count() const { return (int)shown_.size(); }
	bool has_target(const Vector2i &c) const { return target_.has(c); }
	// The shown level, null when none.
	Variant shown_at(const Vector2i &c) const;
	// Bilinear pollution at a world point (tiles): {raw, dying, smog, aloft} (pollution.gd's sample_at).
	Dictionary sample(const Vector2 &point) const;

	// Every shown level moves `step` towards its target (0 where there is none, every target shown first); shown
	// levels at 0 with a target of 0 are dropped. True while any moved.
	bool ease(double step);
	// `image` filled black and the shown levels written in (R dying, G local smog, B the blurred aloft smog where it
	// shows); `far_cur` (FAR_SIZE^2 bytes) zeroed and each far cell's largest dying level put in. `want_smog`: the
	// smog setting above 0 (no canopy otherwise). Returns [far_cur, smoggy chunks (Array of Vector2i, in row order),
	// their bounds (Rect2i)].
	Array write(const Ref<Image> &image, const PackedByteArray &far_cur, const Vector2i &origin,
			const Vector2i &far_origin, bool want_smog);

	// Tests and tools: a map ("raw", "target", "shown") as a Dictionary in its order, and targets and shown levels set.
	Dictionary levels_dict(const String &which) const;
	void set_levels(const Dictionary &target, const Dictionary &shown);

protected:
	static void _bind_methods();
};

} // namespace godot
