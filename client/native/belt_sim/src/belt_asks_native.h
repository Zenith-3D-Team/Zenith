#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// BeltAsksNative: which belt lanes the client asks the bridge to read again, a round of it with every belt update
// (belt_v2_adapter.gd _collect_asks, _wire_asks, _clear_inflight_from_parts). The book of what is asked and not yet
// answered stays the adapter's dictionary, lane -> { sent, attempts, level, topo, pc_replied, pc_tick }. A big base in
// view has some hundred lanes in it, looked through some 70 times a second.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/rect2.hpp>

#include <cstdint>

namespace godot {

class BeltAsksNative : public RefCounted {
	GDCLASS(BeltAsksNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// The engine's own requests (`flat`: lane, level, ... with `leveled`, else lanes) that go out: each lane once, the
	// newest first (what the engine found last is what is wrong now), `most` of them at most, and with a `view` (tiles;
	// without an area: everywhere) only belt v2's lanes that begin in it. `lanes`: the router (has_v2, lane_point).
	static PackedInt64Array wire_asks(const PackedInt64Array &flat, bool leveled, Object *lanes, const Rect2 &view, int64_t most);

	// Takes the lanes `parts` (an update's `bs`) answer out of `inflight`; with `escalate` a bare count (`pc`, `pu`) is
	// only noted there.
	static void clear_inflight(const Array &parts, Dictionary inflight, bool escalate);

	// What is asked in this round, [lanes, levels], and `inflight` as it is after it. `legacy` lanes at `legacy_level`,
	// `due` ones in full, then the engine's (`leveled`: lane, level, ...; `plain`: in full; both `known` to be belt
	// v2's when the caller has looked). An ask not answered in time is repeated, `most_attempts` times at most, and one
	// from another `topo` (the lanes changed) is forgotten.
	static Array collect(Dictionary inflight, Object *lanes, const PackedInt64Array &legacy, int64_t legacy_level,
			const PackedInt64Array &due, const PackedInt64Array &leveled, const PackedInt64Array &plain, bool known,
			int64_t now, int64_t topo, bool escalate, int64_t most_attempts);
};

} // namespace godot
