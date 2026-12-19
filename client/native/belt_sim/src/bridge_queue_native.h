// SPDX-License-Identifier: GPL-3.0-or-later
// BridgeQueueNative: C++ queue coalescing scan and fast message classification/routing helpers
// for scripts/net/bridge.gd. Stateless: any thread may call it.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/variant.hpp>

#include <cstdint>

namespace godot {

class BridgeQueueNative : public RefCounted {
	GDCLASS(BridgeQueueNative, RefCounted)

	bool ef_belt_lane_ = true;

public:
	static constexpr int WK_PLAIN = 0;
	static constexpr int WK_SNAPSHOT = 1;
	static constexpr int WK_BARRIER = 2;
	static constexpr int WK_MASK = 3;

	static constexpr int LANE_BULK = 0;
	static constexpr int LANE_ME = 1;
	static constexpr int LANE_PRIO = 2;
	static constexpr int LANE_CHUNK_DELTA = 3;
	static constexpr int LANE_LIVE = 4;
	static constexpr int LANE_LOD = 5;
	static constexpr int LANE_BELT = 6;
	static constexpr int LANE_SHIFT = 2;
	static constexpr int LANE_MASK = (7 << 2);

	static constexpr int FLAG_IS_DICT = 1 << 5;
	static constexpr int FLAG_HAS_R = 1 << 6;
	static constexpr int FLAG_PRIO_BARRIER = 1 << 7;
	static constexpr int FLAG_BELT_BARRIER = 1 << 8;
	static constexpr int FLAG_CHUNK_OR_ENTS = 1 << 9;
	static constexpr int FLAG_IS_IE = 1 << 10;
	static constexpr int FLAG_IS_DG = 1 << 11;
	static constexpr int FLAG_IS_WELCOME = 1 << 12;
	static constexpr int FLAG_IS_READY = 1 << 13;
	static constexpr int FLAG_IS_DEL = 1 << 14;

	// Twin of bridge.gd _coalesce_skips_do: returns Dictionary { int index -> true } of snapshot
	// entries superseded by a newer complete snapshot in `queue[from_idx..]`. If `waiting_kind` has
	// the same size as `queue`, uses its WK_* bytes to skip plain entries without touching Dictionaries.
	Dictionary coalesce_skips(const Array &queue, int from_idx, bool stop_at_barrier,
			const PackedByteArray &waiting_kind = PackedByteArray()) const;

	// Classifies a single incoming message Variant into a bitmask of WK_*, LANE_*, and FLAG_*.
	int classify_message(const Variant &msg) const;

	// Classifies an Array of incoming messages in one call, returning one int32 bitmask per entry.
	PackedInt32Array classify_batch(const Array &msgs) const;

	// Returns WK_PLAIN / WK_SNAPSHOT / WK_BARRIER for a message Variant.
	int waiting_kind(const Variant &msg) const;

	// Twin of bridge.gd _delta_chunk: returns Vector2i(cx, cy) for add/upd/del messages, or null.
	Variant delta_chunk(const Dictionary &msg) const;

	// Twin of bridge.gd PRIORITY_COMMANDS.has(cmd).
	bool is_priority_command(const String &cmd) const;

	void set_ef_belt_lane(bool on) { ef_belt_lane_ = on; }
	bool get_ef_belt_lane() const { return ef_belt_lane_; }

protected:
	static void _bind_methods();
};

} // namespace godot
