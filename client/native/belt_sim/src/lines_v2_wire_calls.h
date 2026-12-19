#pragma once
// The wire's calls into the engine's junction rules (belt v2 stage 2, track B). GPL-3.0 like the rest of Zenith.
//
// Track A writes the engine side (lines_v2.{h,cpp}: M2-PLAN.md sections 2.2-2.4, 2.7): fates, holds, relabel,
// uid -> line. The wire (lines_v2_wire.cpp) never calls those members directly; it calls these functions, so it
// builds and is tested before they exist. Until the engine has them (LINES_V2_M2_ENGINE defined by the build when
// lines_v2.h declares Engine::add_fate / add_hold / end_hold / relabel), the functions do the nearest thing the M1
// engine can do and report it:
//   add_fate / add_hold  refuse (false); the wire counts the refusal and falls back (a send-back becomes a take at the
//                        output and a put at the input's front: `teleports`);
//   end_hold             nothing;
//   relabel              EV_RENAME (renames in place; the M1 engine has it for the loader fill's provisional ids);
// and every call is also written to a small log (calls_log) the tests read, so what the wire decided is checked
// without the engine's rules behind it.
//
// Contract with track A (names as M2-PLAN.md 2.1 / 2.4; a side's index is the order of the kind-1 junction records
// handed to the engine's build / patch, the same order the wire's set_junctions gets them):
//   bool Engine::add_fate(int32_t side, bool is_join, const Fate &f);        // Fate {uid, out, not_before, at, expire}
//   bool Engine::add_hold(int32_t side, int32_t half, int64_t from, int64_t until);   // until INT64_MAX: open
//   void Engine::end_hold(int32_t side, int32_t half, int64_t until);
//   bool Engine::relabel(uint64_t from_uid, uint64_t to_uid);                 // (optional: EV_RENAME stands in)

#include "lines_v2.h"

#include <cstdint>
#include <vector>

namespace lines_v2 {

struct FateReq {
	uint64_t uid = 0;
	int8_t out = -1;         // 0 / 1; -1 any
	int64_t not_before = 0;  // may not cross at or before this tick (0 none)
	int64_t at = -1;         // crosses on this tick when it can, else the first tick it can (-1: by the rule's own)
	int64_t expire = 0;
};

enum CallKind : uint8_t { CALL_FATE = 0, CALL_HOLD = 1, CALL_END_HOLD = 2, CALL_RELABEL = 3 };

// One call as made (tests; cleared with calls_log().clear()).
struct CallRec {
	uint8_t kind = 0;
	int32_t side = -1;
	int32_t half = -1;
	uint64_t uid = 0;     // fate: the item; relabel: from
	uint64_t uid2 = 0;    // relabel: to
	int64_t a = 0;        // fate: at; hold: from; end_hold: until
	int64_t b = 0;        // fate: not_before; hold: until
	int32_t out = -1;     // fate: output
	bool accepted = false;
};

struct JunctionCalls {
	// Whether the engine carries the junction rules (the build's LINES_V2_M2_ENGINE).
	static bool live();
	static bool add_fate(Engine &eng, int32_t side, const FateReq &f);
	static bool add_hold(Engine &eng, int32_t side, int32_t half, int64_t from, int64_t until, uint64_t front = 0,
			bool force_front = false);
	static void end_hold(Engine &eng, int32_t side, int32_t half, int64_t until, bool all = false,
			bool cancel_finite = false);
	static void begin_batch(Engine &eng);
	static void end_batch(Engine &eng);
	// `from` becomes `to` in place (nothing moves); false when the engine has no `from`.
	static bool relabel(Engine &eng, int64_t tick, int64_t piece, uint64_t from, uint64_t to);
	static std::vector<CallRec> &calls_log();
	static bool log_on;
};

} // namespace lines_v2
