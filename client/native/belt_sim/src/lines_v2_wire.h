#pragma once
// The Lines engine's v1-wire adapter (REDESIGN M1, PROGRESS.md#belt-v2-adapter): what today's `bs` tells about a
// line, turned into the engine's own terms. Pure C++ (no Godot types), GPL-3.0 like the rest of Zenith.
//
// A read is compared, never applied (REDESIGN 2.6). An observation of one piece on the tick the bridge names is
// compared with the engine at that tick (the rewind window takes the engine back to it when the read is older than
// the engine's tick) and comes out as exactly one of:
//   SAME   the piece holds the same items (ids, kinds, stacks, places): nothing is written;
//   PORT   items more or fewer at a port of the piece, the rest where the engine has them: one event each (a put, a
//          take); items new at a line's back (a feed from outside what is loaded, a loader filling) and items gone
//          at its front (a sink, a loader draining) are port events whatever their number;
//   SHIFT  every item of the piece the engine also has is off by the same amount: the blocks they belong to are moved
//          by that much, whole, on one tick (with the port events of the same read);
//   WHOLE  anything else: the line is made again on that tick from the read's items on the piece and the engine's
//          everywhere else (the one bulk change; counted);
//   STALE  older than the rewind window holds: not compared;
//   UNKNOWN the piece isn't the engine's.
// A line whose front is a sink (it leads out of what is loaded, a loader draining into a chest) lets its front items go
// between observations while the observations show its front moving, and holds them once two show the same front
// item at the same place (EV_SINK).
// Every change goes through Engine::apply_now (events stamped with the tick, kept in the undo log): the ledger
// counts each.

#include "lines_v2.h"

#include <atomic>
#include <cstdint>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace lines_v2 {

enum ObsType : uint8_t {
	OBS_READ = 0,  // [0, piece, tick, n, (uid, kind, pos, stack) x n]  (`sl`, `gr`)
	OBS_WALL = 1,  // [1, piece, tick, uid, pos]                         (`ew`: the front item of a lane leading out)
	OBS_CHECK = 2, // [2, piece, tick, count, front, back, front uid, back uid] (`pc`, ids from `pu`, 0 none)
	// M2 (docs: M2-PLAN.md section 4; the junction evidence, only used with set_junctions):
	OBS_HINT = 3, // [3, unit * 2 + side, tick, out0, out1, in0, in1]  (`sx` crossing hint: ids, 0 none)
	OBS_ROW = 4,   // [4, unit * 2 + side, tick, since, f0, f1]          (`sx` packed row: the inputs' standing fronts)
	OBS_HELD = 5,  // [5, piece, tick]                                   (`sh`: an input found as its last `sl` left it)
	OBS_SPOIL = 6, // [6, n, 0, (uid, spoil_tick) x n]                   (`bs` `sp`: spoil ticks for items in `sl`/`gr`)
	OBS_CHECK_EX = 7, // [7, piece, tick, count, front, back, front uid, back uid, total, mid_pos, hash] (`pc` + `pf`)
	OBS_HRUN = 8, // [8, gid, tick, state_stack, kind, total_n, front_uid, front_pos, back_pos, n_keys, key_0..] (`gh`)
};

enum Outcome : uint8_t {
	OUT_SAME = 0,
	OUT_PORT = 1,
	OUT_SHIFT = 2,
	OUT_WHOLE = 3,
	OUT_STALE = 4,
	OUT_UNKNOWN = 5,
	OUT_DIFFER = 6, // a check that doesn't agree (nothing written: the caller asks for the lane)
	// M2: what the evidence pass made of a hint / row / sh, and the positional compare's relabel
	OUT_FATE = 7,    // a hint put an item on the output it was seen on (a fate), or an input's front that had gone (GONE_IN)
	OUT_HOLD = 8,    // a row / sh / hint held an input
	OUT_RELABEL = 9, // equal places, kinds and stacks, other ids: the engine's items took the read's ids, nothing moved
	OUT_BACK = 10,   // an item at an output the read lacked: sent back to its input and held there
	OUT_COUNT = 11,
};

// A splitter side as the wire knows it (the adapter's junction records, in the order the engine's sides have).
struct WireJunction {
	int64_t unit = 0;
	int32_t side = 0; // 0 / 1
	int64_t in_key[2] = {-1, -1};  // lane keys of input half 0 / 1
	int64_t out_key[2] = {-1, -1}; // lane keys of output half 0 / 1
};

// Port events a read may carry anywhere on a line (the design's "one or two items more or fewer at a port").
constexpr int32_t PORT_MAX = 2;
// A sink line's front piece not observed for longer than this is taken as standing (lines_v2_wire.cpp observe()).
constexpr int64_t SINK_QUIET_TICKS = 18;
// The rewrite log's causes of M2 (M1: 10 + the outcome: 11 port, 12 shift, 13 whole line)
// (10 + the outcome, as M1's; the truth log and belt_truth_compare.py name them: 17 fate, 18 hold, 19 relabel, 20 send-back)
constexpr int64_t RW_FATE = 10 + OUT_FATE, RW_HOLD = 10 + OUT_HOLD, RW_BACK = 10 + OUT_BACK, RW_RELABEL = 10 + OUT_RELABEL;
constexpr int64_t HOLD_BACK_TICKS = 12;

struct WireStats {
	int64_t observed = 0;
	int64_t by_outcome[OUT_COUNT] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
	int64_t events = 0;
	int64_t rewinds = 0;
	int64_t sink_holds = 0; // a sink line's front seen standing: held between observations
	int64_t sink_mid_frees = 0; // (--belt-v2-sink-mid-free) held END_SINK loader freed by packed interior forward shift (EV_SINK 0)
	int64_t sink_frees = 0; // seen moving again: let go (EV_SINK 1)
	// (edge flow, --belt-v2-edge-flow) lane keys (a sink line's front piece) the bridge's `ef` runs decide, to the tick in
	// the value: sink_seen's and the quiet rule's holds and let-gos are left out for them (their front still noted)
	std::unordered_map<int64_t, int64_t> edge_owned;
	int64_t edge_runs = 0, edge_open = 0, edge_backs = 0, edge_late = 0, edge_skips = 0;
	bool edge_owns(int64_t key, int64_t tick) const {
		auto it = edge_owned.find(key);
		return it != edge_owned.end() && tick <= it->second;
	}
	bool compare_only = false; // diagnostics: classify, write nothing (BeltLinesNative.set_compare_only)
	int64_t sink_quiet = SINK_QUIET_TICKS; // (BeltLinesNative.set_sink_quiet, --belt-v2-sink-quiet)
	bool shift_tail = true; // a shift moves its block from the read back only (--belt-v2-shift=block: the whole block)
	// A draining loader's front read with its front item at the lane's end (place 0, where a free drain never leaves one)
	// holds the line at once, back-dated to the tick that item reached the end (--belt-v2-sink-stand=off: only two reads
	// seeing the front stand, back-dated to the first of them, or SINK_QUIET_TICKS with none).
	bool sink_stand = true;
	// (--belt-v2-sink-first=on; off by default, round 4) A sink line's front observations of an update decide its hold /
	// let-go before the update's other reads are compared (in tick order with them, a hold back-dated past an earlier
	// read's correction replayed that correction's stale snapshot; but in game the pre-pass made sink lines worse).
	bool sink_first = false;
	// (--belt-v2-sink-first=held, round 7) sink_first only for a line held now: its front read showing the loader going
	// again is taken before the update's other reads of the line (they were read on the same tick, moving, and were
	// compared against the held line first: a shift of every lane, then replayed over by the back-dated let-go); a free
	// line's reads in tick order as before (sink_first on every line held draining lines on a front read the other
	// reads had not yet put right: frozen underground and loader rows, live)
	bool sink_first_held = false;
	// A draining loader's line already held, read with a front item at the lane's end that is another item: still held
	// (--belt-v2-stand-hold=off: a new front item counted as moving, so the line was let go and drained on, round 4).
	bool stand_hold = true;
	// (--belt-v2-stand-early, on; off = round 5: only a front at 0) with the game's drain rule, a draining loader's
	// front item read at DRAIN_SEEN - speed or less was at DRAIN_SEEN or less the tick before and not taken: stopped
	bool stand_early = true;
	// (--belt-v2-quiet-redo, on; off = round 5) a hold from quiet time is a guess at the stop's tick (the last read's):
	// the next front read that shows the stop with another front item than the engine's takes it back (the line free
	// again, its history replayed) and holds it as that read says (stand_early's back-dating)
	bool quiet_redo = true;
	// (--belt-v2-quiet-at=<ticks>, round 8; 0 = round 7: at the last front read) a hold from quiet time is made this many
	// ticks after the last front read
	int64_t quiet_after = 0;
	// (--belt-v2-put-backdate, on; off = round 5) A read with one item new to the line on a lane a drill drops onto
	// (put_spots: lane key -> the drills' drop places, from the bridge's `ss`): the game's put, back-dated to the tick the
	// item would have left the drop place (k = (spot - pos) / speed ticks, the game's put rules then), tried first; kept
	// when the read is then the same as the engine (the items behind slowed as the walk has them), else taken back and
	// the read compared as before (a port event on the read's tick and a shift of the items behind).
	bool put_backdate = true;
	std::unordered_map<int64_t, std::vector<int32_t>> put_spots;
	int64_t puts_backdated = 0, puts_backdate_tried = 0;
	// (--belt-v2-new-backdate=<ticks>, track round 4; 0 = before) a read's one item new to the line, no drop place
	// known: put that many ticks back upstream at the line's speed, kept only when the read then agrees
	int64_t new_backdate = 0;
	int64_t new_backdated = 0, new_backdate_tried = 0;
	// (--belt-v2-new-backdate-only=new|any, integration round) new: only an item the engine has nowhere (a drill's put, not
	// an item a merge, splitter or side-load brought from another line: on the bus those back-dated puts were wrong and
	// each try rewinds the engine, worker 20 -> 270 ms an update); any = track round 4
	bool new_backdate_any = false;
	// (--belt-v2-backdate-batch=on) an update's new-item back-dates tried together (observe_impl); batches = the
	// engine rewinds they took (off: a rewind for each try and each take-back, as before)
	bool new_backdate_batch = false;
	int64_t new_backdate_batches = 0;
	int64_t quiet_redos = 0;
	// A shift on an open line leaves the items another read or wall of the same update names where they are (that read
	// puts them right at its tick): only the part of the blocks between them moves (--belt-v2-shift-keep=off: the
	// whole blocks, before; a stopped line's whole queue stepped back when a read behind it shifted).
	bool shift_keep = true;
	int64_t shift_kept = 0; // shifts that left covered items where they were
	// (--belt-v2-shift-run, round 8; off = round 7) a shift moves only the run of items around the read's own whose
	// neighbours are at most GAP + |shift| apart (lines_v2_wire.cpp shift_run)
	bool shift_run = false;
	int64_t shift_runs_cut = 0;
	int64_t shift_front_kept = 0, shift_front_filled = 0;
	int64_t row_fates = 0;
	int64_t wall_renames = 0; // (BUS_WALL_RENAME)
	int64_t read_slips = 0; // (BUS_READ_SLIP)
	int64_t names_left = 0; // (BUS_NAMES_LEAVE)
	int64_t shift_rooms = 0, shift_room_items = 0; // (BUS_SHIFT_ROOM)
	int64_t shifts_far = 0; // (BUS_SHIFT_FAR)
	int64_t shifts_ring_far = 0; // (BUS_RING_FAR)
	std::unordered_map<int64_t, int64_t> read_at; // (BUS_SHIFT_FAR) lane key -> tick of its last read
	struct StandSeen {
		int64_t tick = -1;
		uint64_t hash = 0;
	};
	std::unordered_map<int64_t, StandSeen> stand_seen; // (BUS_STAND_FILL) lane key -> its last read
	std::unordered_set<int64_t> stand_stops; // (BUS_STAND_FILL) lanes a circuit or frost ever stopped: a gap can stand there
	int64_t stand_fills = 0, stand_fill_items = 0; // (BUS_STAND_FILL)
	int64_t shifts_touch = 0; // (BUS_SHIFT_TOUCH)
	int64_t row_hint_fronts = 0, row_taught = 0; // (BUS_ROW_HINT_FRONTS, BUS_ROW_TEACH) rows changed, hints made of rows
	// (--belt-v2-ring-shift, track round) a shift on a ring (one line, its own next): 0 tail = round 9 (the read's
	// items and every item behind them to the line's back, the cut's: on a packed express ring a read just ahead of the
	// cut moved the items past it, their crossings lost the seam's extra step and the run behind drifted, more reads,
	// more shifts), 1 run = tail then shift_run's run around the read's items, 2 own = only the read's own items
	int ring_shift = 0;
	int64_t ring_shifts_cut = 0;
	// ---- M2, track B (docs/belt-v2 + PROGRESS.md#belt-v2-m2-b) ----
	// (--belt-v2-relabel, on) Equal places, kinds and stacks with other ids are relabelled, nothing moves; a read whose kinds
	// and stacks run in the same order and whose places differ by one amount is relabelled first, then shifted by id.
	bool relabel = true;
	// (--belt-v2-whole-preserve, default off) OUT_WHOLE on one piece preserves packed same-line items outside [lo, hi) with temp_uid().
	bool whole_preserve = false;
	// (--belt-v2-sink-inherit, on) END_SINK lines extended or shrunk across patch/rebuild inherit held/free state from
	// their surviving pieces instead of resetting to sink_free or guessing stand_still
	bool sink_inherit = true;
	int64_t whole_preserved = 0;
	// (--belt-v2-hints, on) `sx` and `sh` evidence is used (fates and holds); off: reads only
	bool hints = true;
	// (--belt-v2-evidence=<mask>, a measuring switch; 15 = all) which junction evidence decides: 1 a hint's item seen on the
	// other output (fate), 2 a hint's input front behind items the engine still has (fates), 4 a hint's input front the
	// engine crossed (send-back), 8 an output read lacking an item the engine crossed lately (send-back + hold)
	int32_t evidence_mask = 15;
	// (--belt-v2-absent-place, on; off = track B's rule) an output read with an item of the engine's kind and stack within half a
	// gap of an item the engine crossed lately is that item under another id: no send-back
	bool absent_by_place = true;
	// (--belt-v2-sink-quiet-out=<ticks>, default 7 = the bridge's update period + 1; 0 = sink_quiet) A lane leading out is
	// checked by the bridge on every update's own tick and sent whenever it changed, so one update without it says it
	// stood; loaders keep sink_quiet.
	int64_t sink_quiet_out = 7;
	// An open hold ends after this many ticks without a row (v1's rule); a send-back's hold lasts HOLD_BACK_TICKS
	int64_t hold_max_ticks = 1800;
	std::vector<WireJunction> junc;
	std::unordered_map<int64_t, int32_t> jside;                        // unit * 2 + side -> index in junc
	std::unordered_map<int64_t, std::pair<int32_t, int32_t>> jrole;    // lane key -> (index, 0/1 input half, 2/3 output half + 2)
	// Open holds the rows / sh made, per (index * 2 + half): the front they name (0 unknown), when they began
	struct OpenHold {
		uint64_t front = 0;
		int64_t from = -1;
		int64_t seen = -1; // the tick of the last row / sh naming it
	};
	std::unordered_map<int64_t, OpenHold> open_holds;
	// (BUS_ROW_FLOW) per (index * 2 + half): last front seen in OBS_ROW and last tick it changed (preserved across set_junctions)
	struct RowFlow {
		uint64_t last_front = 0;
		int64_t last_change_tick = INT64_MIN;
		int32_t consec = 0;
		int64_t last_seen_tick = INT64_MIN;
		int32_t last_fpos = -1;
	};
	std::unordered_map<int64_t, RowFlow> row_flow;
	int64_t row_flow_finite = 0, hold_cancel_finite = 0;
	int64_t shift_packed = 0, shift_packed_relabel = 0, shift_packed_cap = 0;
	int64_t no_stack_drops = 0;
	// (--belt-v2-packed-quiet=<n>, wave 2) quiet sub-threshold phase shifts on packed splitter-input chains (1/256 tile; 0 = off)
	int32_t packed_quiet = 0;
	// (--belt-v2-row-mid=<percent>|off, v2s-frz) an OBS_ROW naming a new front lets the old front cross that percent of the way
	// from the row's `since` (the old front's last seen tick) to the row's own tick, not at `since` + 1: the game's crossing is
	// somewhere in between (the bridge samples every few ticks), the earliest guess ran the engine up to a slot's walk ahead.
	int32_t row_mid = 0;
	// (--belt-v2-row-since-max=<ticks>|off) an OBS_ROW's `since` counts as at most this many ticks before the row (0 = as the
	// row says). The bridge leaves standing sides unread for a while, so a row can say the old front was last seen 30 ticks
	// ago; let go from there, the line ran free for all of it (up to 11 items where the game let one or two through).
	int32_t row_since_max = 0;
	int64_t row_since_cut = 0;
	int64_t packed_quiet_skips = 0;
	// (--belt-v2-shift-quiet=<n>, alt/v2s-stS) a read whose items are all the engine's, all off by one small |d| <= n
	// (1/256 tile), on any line: not a shift (a 5-unit sub-tick phase left by a splitter hand-over made 2,000 rewrites)
	int32_t shift_quiet = 0;
	int64_t shift_quiet_skips = 0;
	// (--belt-v2-wall-quiet=<n>|off, default 4) suppress tiny +1..n backward shifts on lines whose front block
	// already rests at its stop wall (cumulative curve fixed(len) rounding); step_line() would walk them right back.
	int32_t wall_quiet = 4;
	int64_t wall_quiet_skips = 0;
	// (--belt-v2-shift-no-overlap=on|off, default on) ignore covered-item anchors on the read piece inside shift_span
	// and drop unshifted/stale items colliding within < GAP of shifted/added OUT_SHIFT targets.
	bool shift_no_overlap = true;
	int64_t shift_overlap_drops = 0;
	// (--belt-v2-whole-carry-guard=on|off, Experimental, default on, grad 0.3.4) restore keep_move [0, L.length) +
	// >= GAP/2 collision guard on OUT_WHOLE off-piece carries against unread all, prior moved, and R targets.
	bool whole_carry_guard = true;
	// (--belt-v2-sink-shift-cap=on|off, Experimental, default on, grad 0.3.4) cap interior non-loader END_SINK packed
	// shifts far beyond normal travel (d < -max(4*GAP, 12*speed), all.front().place + d < 0, pi != front) without
	// triggering try_packed() OUT_RELABEL on END_SINK; skip BUS_SHIFT_FRONT+FILL together only on unheld unobserved non-loader END_SINK.
	bool sink_shift_cap = true;
	// (--belt-v2-sink-shift-rehold=on|off, Experimental, owner belt-v2, default on, grad 0.3.4) allow EV_SINK(mode=0)
	// re-hold on non-loader END_SINK when a packed shift is an exact whole-slot backward shift (d >= GAP, d % GAP == 0,
	// E.size() >= 2, R.size() == E.size(), matched shifted items) even when xs/ms are non-empty (stop-go front shift).
	bool sink_shift_rehold = true;
	// (--belt-v2-sink-mid-free=on|off, Experimental, default on, grad 0.3.4) free a held END_SINK SHAPE_LOADER line
	// when a packed read on an interior piece shows block-0 items moving strictly forward.
	bool sink_mid_free = true;
	// (--belt-v2-row-flow-bp=on|off, Experimental, default off, grad 0.3.4) on OBS_ROW with row_flow=on, suppress
	// deferred o.tick + 7 HOLD_OPEN when all valid target outputs are verified free-flowing (default off: falsifier
	// regressed place% +0.028 pp on bus-stand-v2).
	bool row_flow_bp = false;
	// (--belt-v2-cross-piece-ask=on|off, Experimental, default on, grad 0.3.4) enqueue lvl=5 ask when OUT_WHOLE /
	// OUT_SHIFT empties or pulls items from an unread same-line piece Q not covered in the same batch.
	bool cross_piece_ask = true;
	// (--belt-v2-rw-coalesce=on|off, Diagnostic, default off, grad 0.3.4) coalesce log_rewrites() per (tick, key)
	// within a batch before emitting to st.rw (suppressing pure before==after transient round-trips).
	bool rw_coalesce = false;
	// (--belt-v2-pc-escalate=on|off, Experimental, default on, grad 0.3.4) emit lvl=5 on genuine UID/pf/hash mismatch
	// in OBS_CHECK / OBS_CHECK_EX, reserving lvl=2/3 strictly for pure position/phase drift.
	bool pc_escalate = true;
	// (--belt-v2-temp-ttl=<ticks>|off, Experimental, default 240, grad 0.3.4) track first-seen tick per unresolved
	// PROV_TEMP UID; once persistent >= temp_ttl ticks, emit a deduplicated throttled lvl=5 ask for its holding piece.
	int64_t temp_ttl = 240;
	// (--belt-v2-hidden-gap=on|off, Experimental, default on, grad 0.3.4) allow observed_gap on over-capacity
	// SHAPE_HIDDEN pieces (e.g. len=256 kind=4 lines carrying 20 items spaced 12..13) and carry it across rebuild/compose.
	bool hidden_gap = true;
	// (--belt-v2-ew-budget=on|off, Experimental, default on, grad 0.3.4) bound isolated ew (OBS_WALL) front-UID
	// transitions on non-loader END_SINK lines to a 1-slot EV_SINK(mode=2) budget instead of unbounded mode=1.
	bool ew_budget = true;
	// (--belt-v2-creep-budget=on|off) a lane leading out that a read or a wall shows moving slower than half the belt's speed since the
	// read before goes only as far as that read shows (EV_SINK mode 2) and stands till the next one. Off: another front item
	// than last time lets the line run free, and a full line that creeps ran off at the edge of the loaded belts.
	bool creep_budget = true;
	int64_t creep_lets = 0, creep_stays = 0;
	// (--belt-v2-edge-names=on|off) a read of a lane leading out whose items stand where the engine has them, of the same kinds, under
	// other names: only the names change, as on any other line. Before, the names decided: items were taken off a full lane and the
	// rest pushed up, a hole a read.
	bool edge_names = true;
	// (--belt-v2-cross-kept) an input's read that still shows an item: it had not crossed by then. drawn_tick: the picture's
	// (told every frame, from another thread), whose crossings are not taken back.
	struct DrawnTick {
		std::atomic<int64_t> v{ -1 };
		DrawnTick() = default;
		DrawnTick(const DrawnTick &o) : v(o.v.load(std::memory_order_relaxed)) {}
		DrawnTick &operator=(const DrawnTick &o) {
			v.store(o.v.load(std::memory_order_relaxed), std::memory_order_relaxed);
			return *this;
		}
	};
	bool cross_kept = false;
	DrawnTick drawn_tick;
	int64_t kept_seen = 0, kept_back = 0;   // items a read showed on the input that had crossed here / taken back
	int64_t kept_drawn = 0, kept_late = 0;  // left: already in the picture / out of the ring's reach
	int64_t kept_waits = 0, kept_not_gone = 0, kept_far = 0;
	std::unordered_map<int64_t, int64_t> kept_tick; // side * 2 + input -> its newest read
	std::vector<int32_t> kept_skip; // (one update) the reads not compared
	// (--belt-v2-cross-date) a crossing's tick from two reads of the input
	struct DateRead {
		int64_t tick = -1;
		std::vector<std::pair<int64_t, uint64_t>> items; // [place, uid], front first
	};
	bool cross_date = false;
	std::unordered_map<int64_t, DateRead> date_read; // side * 2 + input -> its last read
	int64_t dated = 0;
	int64_t creep_runs = 0; // (walls that looked like creeping but fit a lane at full speed: left to the rules before)
	// (--belt-v2-packed-no-dup=on|off, Experimental, default on, grad 0.3.4) in try_packed(), skip slots whose
	// shift source src = q + k is already placed by R (rset) instead of minting duplicate temp_uid()s.
	bool packed_no_dup = true;
	// (--belt-v2-same-line-keep=on|off, Experimental, default on, grad 0.3.4) in handle_same_line_case_b(),
	// preserve unread packed same-line neighbor item count via temp_uid() + lvl=5 ask when displaced < stolen.
	bool same_line_keep = true;
	// (--belt-v2-ring-wrap=on|off, Experimental, default on, grad 0.3.4) on closed loops (L.next_line == li),
	// normalize shift deltas to shortest signed ring delta mod L.length and wrap shifted places mod L.length
	// instead of clipping items off [0, L.length).
	bool ring_wrap = true;
	struct TempTrack {
		int64_t first_seen = -1;
		int64_t last_asked = -1;
		uint64_t gen = 0;
	};
	std::unordered_map<uint64_t, TempTrack> temp_seen;
	std::unordered_map<int64_t, int64_t> temp_piece_asked;
	int64_t temp_scan_tick = -1;
	int64_t temp_next_due = INT64_MAX;
	uint64_t temp_scan_gen = 0;
	int64_t temp_asks = 0;
	// the last item sent back and how often running (a second send-back of one item asks for the lanes round it)
	std::unordered_map<uint64_t, int32_t> sendback_n;
	std::vector<int64_t> asks; // lane keys the wire wants read again (take_asks)
	std::vector<std::pair<int64_t, uint8_t>> asks_leveled; // (key, level 1..5)
	int64_t asks_suppressed = 0;
	// the newest read of each splitter input, [tick, n, (uid, kind, pos, stack) x n]: `sh` replays it
	struct InputRead {
		std::vector<int64_t> data;
		int64_t front = 0; // UID at the smallest position in the retained read
		int64_t named_tick = -1, named_uid = 0;
		int64_t changed_at = INT64_MAX, changed_through = -1, asked_at = -1;
		void note_front(int64_t tick, int64_t uid);
		void refresh_front();
		bool stale_at(int64_t tick) const { return changed_at != INT64_MAX && tick >= changed_at; }
	};
	std::unordered_map<int64_t, InputRead> last_in_read;
	int64_t replayed_sh = 0, stale_sh = 0, packed_slot_corrections = 0;
	int64_t fates = 0, fates_refused = 0, holds = 0, holds_refused = 0, hold_ends = 0, holds_end_fallback = 0;
	int64_t sendbacks = 0, sendbacks_refused = 0, relabels = 0, teleports = 0;
	int64_t ev_hint = 0, ev_row = 0, ev_held = 0, ev_gone_in = 0, ev_absent_out = 0;
	int64_t seen_out_ok = 0, seen_out_fixed = 0, front_ok = 0, front_ahead = 0, front_back = 0;
	int64_t evidence_us = 0;
	// (BeltLinesNative.set_rewrite_log_on / take_rewrites, the belt truth log) corrections' lane changes, flat
	bool rw_on = false;
	std::vector<int64_t> rw;
	int64_t sink_stands = 0; // holds made by that rule
	int64_t temp_back = 0; // (BUS_TEMP_BACK) temporary ids given back
	int64_t hold_end_moved = 0, hold_end_other = 0, hold_end_row = 0;
	int64_t row_span[16] = {}; // (v2s-frz diagnostic) o.tick - since of the rows that ended a hold, 0..14, 15 = more
	int64_t hold_kept_rows = 0, hold_end_timer = 0;
	int64_t hold_kept_reads = 0; // (--belt-v2-hold-end=all) reads of a standing input that kept its hold
	int64_t rekind_ahead_n = 0;
	int64_t rekind_best = 0, rekind_best_weak = 0, rekind_best_none = 0; // (BUS_REKIND_BEST) reads renamed / too few votes / none
	int64_t rekind_shifts = 0, rekind_shift_items = 0; // (BUS_REKIND_SHIFT) line renames, ids they moved on
	int64_t gone_backdated = 0;  // (--belt-v2-gone-backdate)
	int64_t gone_more = 0;       // (--belt-v2-gone-all) items past the front a read named crossed
	int64_t rekinded = 0, rekind_reads = 0; // (BUS_READ_REKIND) items renamed/re-kinded in place, reads it took
	int64_t renamed = 0;     // (Engine::fill_loaders) loader puts the engine made, given the game's ids by a read
	// observe()'s time (µs, steady clock): the whole call, its rewind, the steps to each observation's tick, the step
	// to the update's tick after them (the rest is comparing and correcting)
	int64_t us_total = 0, us_rewind = 0, us_steps = 0, us_tail = 0;
	// A sink line's front item as last observed, by its front piece: uid, place in the piece, tick.
	struct FrontSeen {
		uint64_t uid = 0;
		int32_t pos = -1;
		int64_t tick = -1;
		// (--belt-v2-quiet-redo) the tick of a hold made from quiet time alone (no read showed the stop yet); -1 none
		int64_t quiet_at = -1;
	};
	std::unordered_map<int64_t, FrontSeen> front_seen;
	// (--belt-v2-predict-takes) A hand's pick is told to within `within` ticks (at most HAND_WITHIN_MAX): when its lane was read
	// inside [tick - within, tick) that read had the item off already (15 of 15 such picks of track station I), and a take
	// would take a second one, so it is left to the read. The last reads' ticks by lane, kept once a hand has picked.
	bool hand_reads = false;
	struct ReadTicks {
		int64_t at[4] = { -1, -1, -1, -1 };
		int32_t next = 0;
	};
	std::unordered_map<int64_t, ReadTicks> lane_reads;
	int64_t lane_reads_swept = 0; // (the tick old lanes were last dropped: at most every 120 ticks)
	int64_t hand_takes_read = 0; // picks left to a read of their window
	void note_lane_read(Engine &eng, int64_t key, int64_t tick);
	// Whether a hand's pick on `tick` off lanes `a`, `b` (-1 none) is in a read already.
	bool hand_pick_read(int64_t a, int64_t b, int64_t tick, int64_t within);
	// ---- M2 bus fixture round (PROGRESS.md#belt-v2-m2-bus), each bit behind its own v2 switch ----
	// BUS_SINK_KEEP (--belt-v2-sink-keep): a sink line's hold kept across rebuild_keep (build() made every line free again,
	// so each rebuild drained every standing lane-out an update's worth), and a line whose front is a lane leading out of
	// what is loaded, never seen before, starts held (a lane at the loaded area's edge drained till the next lanes came:
	// the bus's standing lines lost one or two items each, ids two places off on the whole line ever after)
	int32_t bus_fix = 0;
	int64_t sink_kept = 0, sink_start_held = 0, sink_start_frees = 0;
	bool sink_start_free = false; // (--belt-v2-sink-start-free) a lane stood as a guess and first read moving is free from its making
	// (--belt-v2-sink-guess-backdate) a lane held only as a start guess (sink_state_after: no read had shown it) is let go
	// back-dated to the guess, not to the first read that saw its front (that read never saw it stand). sink_guess: front
	// key -> tick of the guess, until two reads show the front standing (confirmed) or it is let go.
	bool sink_guess_backdate = true;
	// (--belt-v2-sink-guess-new, default off): off holds unobserved new/boundary non-loader END_SINK lines until
	// draining is observed; on restores legacy optimistic sink_free=true for unobserved END_SINK boundaries.
	bool sink_guess_new = false;
	// (--belt-v2-sink-hold-rebuild, default on = as before; only with sink_guess_new off) on: a rebuild holds every non-loader lane
	// leading out whose draining no read had confirmed, one that was moving too. Lanes are rebuilt at every chunk edge, so a
	// packed belt stood and piled up till the next read each time (track station A: 445 untouched rewrites, W: 18% off).
	bool sink_hold_rebuild = true;
	std::unordered_map<int64_t, int64_t> sink_guess;
	std::unordered_set<int64_t> sink_confirmed_free;
	int64_t sink_guess_frees = 0;
	// (--belt-v2-sink-trace=<file>, off by default) one line a sink lane's start guess, keep, read and hold/let-go
	std::string sink_trace;
	int64_t line_relabels = 0, line_relabel_items = 0;
	int64_t pf_checks = 0, pf_differ = 0;
	std::unordered_map<uint64_t, int64_t> sp_map; // (M5) uid -> spoil_tick from OBS_SPOIL
};
constexpr int32_t BUS_SINK_KEEP = 1;
// BUS_LINE_RELABEL (--belt-v2-relabel-line): a read with the engine's places, kinds and stacks whose ids the engine has
// elsewhere on the same line takes them by swaps (M2-PLAN 4.2 step 1), nothing moves; before, the relabel was refused and
// the ids' offset shifted the whole packed run by whole gaps, undone by the walk the next ticks, every read again
constexpr int32_t BUS_LINE_RELABEL = 2;
// BUS_RELABEL_SWAP (--belt-v2-relabel-swap): a piece's relabel done as the engine's swaps in order (each read id taken
// where it is, what it displaces goes there) instead of through temporary ids: when one of the renames was refused (an
// id on another line with another kind or stack), the temporary id was swapped onto a real item and stayed there for
// good (a phantom the drawing and every later compare carried: a provisional id no read ever names)
constexpr int32_t BUS_RELABEL_SWAP = 4;
// BUS_READ_REKIND (--belt-v2-read-rekind, bus round 5): a read whose items stand at the engine's places (same count, every
// place equal) but with other ids or kinds (a packed chain's item order shifted) renames and re-kinds the engine's items
// in place; an id the read names elsewhere in the engine takes the freed one. Nothing is removed or added, so no room
// opens. (--belt-v2-relabel-line/-swap need kinds and stacks alike; this is for the reads where they differ.)
constexpr int32_t BUS_READ_REKIND = 8;
// BUS_TEMP_BACK (--belt-v2-temp-back, bus round 6): a relabel through temporary ids whose last rename is refused gives the
// item its own id back instead of leaving the temporary (provisional) one, which patches and reads drop as not the game's.
constexpr int32_t BUS_TEMP_BACK = 16;
// BUS_REKIND_SHIFT (--belt-v2-rekind-shift, bus round 9): a read whose items stand at the engine's places but whose ids the
// engine has k items further back on the same line in order: the line's ids are k behind (a packed line that missed its
// trickle steps); every item on the line takes the id of the item k behind it, not only the read's piece.
constexpr int32_t BUS_REKIND_SHIFT = 32;
// BUS_REKIND_AHEAD (--belt-v2-rekind-shift=both): the same when the engine's ids are k items ahead (each item takes the id
// of the item k in front of it, the front k take provisional ids, the back k ids are dropped).
constexpr int32_t BUS_REKIND_AHEAD = 64;
// BUS_REKIND_BEST (--belt-v2-rekind-shift=best, bus round 10): k by vote, each read item against the engine's item at its
// place on the piece; the counts and places need not all agree (items new or gone on the piece).
constexpr int32_t BUS_REKIND_BEST = 128;
// BUS_SHIFT_FRONT (--belt-v2-shift-front=keep|fill, bus round 18): a read's shift backwards (d > 0) of a run that holds
// the line's lead item standing at the line's end leaves the items ahead of the read's own where they are: the game's
// front stands at its splitter too, and moving it back emptied the line's front, which then flowed for d / speed ticks
// while the game stood (most of the bus-stand fixture's item-ticks off by place). Before: the whole run moved back.
constexpr int32_t BUS_SHIFT_FRONT = 256;
// BUS_SHIFT_FILL (--belt-v2-shift-front=fill): the same, and the room this leaves between the kept front and the moved
// items is filled with packed PROVISIONAL items of the kept hindmost's kind and stack (the game's items the engine lacks;
// a read renames them in place) instead of a gap the walk closes.
constexpr int32_t BUS_SHIFT_FILL = 512;
// BUS_ROW_FATES (--belt-v2-row-fates, bus round 20): a standing row whose front for a half changed while the hold goes on
// (--belt-v2-hold-keep-any: an output-limited side trickling one slot at a time) makes the items the engine has ahead of
// the new front GONE fates by the row's tick, so the held engine crosses them then; before, only the next read of the
// input (5-10 ticks later) moved them, and the whole chain behind stood those ticks while the game's moved.
constexpr int32_t BUS_ROW_FATES = 1024;
// BUS_ROW_FATES_SINCE (--belt-v2-row-fates=since): the fates at the tick after the row's `since` instead of its own tick.
constexpr int32_t BUS_ROW_FATES_SINCE = 2048;
// BUS_ROW_HOLDS (--belt-v2-row-holds=front, bus round 22): preserve open_holds across set_junctions, store front uid on
// row holds (ending all open holds at `since` and starting the new front's hold from `since` without hold_keep_any),
// keep matching front holds on OBS_READ even when gone==true, and batch apply_decisions replays per component.
constexpr int32_t BUS_ROW_HOLDS = 4096;
// BUS_ROW_FLOW (--belt-v2-row-flow=on|off, bus round 3): flowing splitter OBS_ROW (front changed within 24 ticks) emits a
// finite hold [h_from, o.tick] instead of HOLD_OPEN; OBS_READ tightens standing check to fpos <= 2; end_hold cancels
// finite holds (e.g. 12-tick ABSENT_OUT holds) when reads/rows prove movement.
constexpr int32_t BUS_ROW_FLOW = 8192;
// BUS_SHIFT_PACKED (--belt-v2-shift-packed=on|off, bus round 3): decompose |d| >= GAP shifts on packed runs into whole-slot
// ID offset k + minimal phase residual r (|r| <= GAP/2) without carving holes; log OUT_RELABEL when physical places are
// unchanged (r == 0); cap physical shifts on packed lines to <= 2*GAP.
constexpr int32_t BUS_SHIFT_PACKED = 16384;
// BUS_NO_STACK (--belt-v2-no-stack=on|off, bus round 3): guard refused-sendback ev_put at pos=0 against occupied front
// (place < GAP) and clamp shift_span moved items against covered ahead/behind boundaries.
constexpr int32_t BUS_NO_STACK = 32768;
// BUS_ROW_FLOW_FREE (--belt-v2-row-flow=free, wave 3): OBS_ROW only ends old holds when front changes (or f == 0) and
// never opens any HOLD_OPEN; relies on SplitSide::cross() + OBS_HELD (sh) + ABSENT_OUT.
constexpr int32_t BUS_ROW_FLOW_FREE = 65536;
// BUS_ROW_FLOW_STAND (--belt-v2-row-flow=stand, wave 3): OBS_ROW opens HOLD_OPEN only when confirmed standing
// (repeated same front or o.tick - since >= 12 with unchanged front); otherwise emits finite [o.tick, o.tick] only.
constexpr int32_t BUS_ROW_FLOW_STAND = 131072;
// BUS_ROW_FLOW_ADAPTIVE (--belt-v2-row-flow=adaptive): OBS_ROW opens HOLD_OPEN on initial sighting
// (prev_front == 0, protecting standing splitters like train balancers from initial drain) or when unchanged for
// >= 24 ticks since last front change; when the front changed (or within < 24 ticks of a change on an alternating
// 2-input splitter), emits finite [o.tick, o.tick] only so SplitSide::cross() flows continuously without vacuums.
constexpr int32_t BUS_ROW_FLOW_ADAPTIVE = 262144;
// BUS_ROW_HINT_FRONTS (--belt-v2-row-hint-fronts=on|off): the bridge ends a side's packed rows with a row of no fronts in the
// very update in which it hints a crossing of that side (belt_sim_watch.lua sxp_leave), and begins them again an update or
// more later. Both fronts were free in between, and a line in front of a standing splitter let one or two items over that
// the game still held: a hole behind it. The hint names the fronts of that same tick, so such a row holds those.
constexpr int32_t BUS_ROW_HINT_FRONTS = 524288;
// BUS_ROW_TEACH (--belt-v2-row-teach=on|off): a packed row's fronts are evidence as a hint's are: an item the engine let
// over although the game still has it at the input's front goes back, and those ahead of the named front cross. Before, a
// row only held whatever stood at the engine's front, so a side once ahead of the game stayed ahead.
constexpr int32_t BUS_ROW_TEACH = 1048576;
// BUS_WALL_RENAME (--belt-v2-wall-rename=on|off): an `ew` naming an item the engine has WALL_RENAME_MIN or more places
// behind the line's front, while the front item stands where the game's stands and is of the same kind and stack: only the
// names differ, and the two swap theirs. Before, everything ahead of the named item was taken off and the line pulled
// forward: 40-60 items gone at once from a standing line, and the hole ran up the line for up to 15 s.
constexpr int32_t BUS_WALL_RENAME = 2097152;
// BUS_READ_SLIP (--belt-v2-read-slip=on|off): rekind-shift and read-rekind also for a packed read caught between two steps
// (every item off the engine's by the same less than a gap). Before, such a read went by its ids: with those k places back
// the k items ahead were taken off and the line ran up into the room, which went on as a hole up to the splitters behind.
constexpr int32_t BUS_READ_SLIP = 4194304;
// BUS_NAMES_LEAVE (--belt-v2-names-leave=on|off): a packed run whose names are k places off is renamed by turning its names
// round; the k names that fall off one end belong to belts beyond that end, so the k places at the other end get unknown
// names. Before, they got the names that fell off: ids up to the run's length away from where the game has them, and the
// next read naming one of those moved the whole lane by that distance.
constexpr int32_t BUS_NAMES_LEAVE = 8388608;
// BUS_SHIFT_FAR (--belt-v2-shift-far=on|off): on a line whose end a sink holds, a shift away from the end by more than
// the lane can have run since its last read (one id agreeing: any read of the line; several: the older read of the belt read
// and of the belts the ids are on) rests on wrong names: only the belt that was read is written. Before, the whole lane
// moved, up to 15 full belts emptied at once until the next read.
constexpr int32_t BUS_SHIFT_FAR = 16777216;
// BUS_SHIFT_TOUCH (--belt-v2-shift-touch=on|off): a shift towards the line's end takes only the items behind that touch the
// ones read (GAP apart): only those were held up with them. Before, everything within GAP + |shift| of the next came along,
// on an underground (items 128 apart) the whole row, which had been right.
constexpr int32_t BUS_SHIFT_TOUCH = 33554432;
// BUS_SHIFT_ROOM (--belt-v2-shift-room=on|off): a read's shift backwards (d > 0) that tears two items apart which touched: the
// room between them gets provisional items of the front one's kind, on a moving line too (BUS_SHIFT_FILL: only where the line's
// lead stands at its end). The next read there names them or takes them off. Not on a line that ends at a sink: what the sink
// took is no lack there (tried: y -18.25 of the standing recording 7.8 -> 295 missing item-s).
constexpr int32_t BUS_SHIFT_ROOM = 67108864;
// BUS_STAND_FILL (--belt-v2-stand-fill=on|off): two reads of a piece with the same ids at the same places: the lane stood, so
// the room the engine has ahead of them up to the next item gets unknown items (stand_fill)
constexpr int32_t BUS_STAND_FILL = 134217728;
// BUS_RING_FAR (--belt-v2-ring-far=on|off): a line that runs into itself is not shifted by more than 2 * GAP when it is three
// quarters full (a touching row looks the same a few places on: only the names are wrong, e.g. one that came back at a renamed
// run's other end), nor, less full, by more than the lane can have run since its reads (BUS_SHIFT_FAR's rule, both ways round).
// Only the belt read is written, a name read here gets an unknown one where it was. Before, the loop moved by the distance of
// that one name, and up to 26 belts of a full lane went empty. The weakness is older than 0.3.4; how often it shows depends on
// the stream.
constexpr int32_t BUS_RING_FAR = 268435456;
constexpr int32_t WALL_RENAME_MIN = 8, WALL_RENAME_NEAR = 24; // places (items); 1/256 tile

class Wire {
public:
	// The observations (flat, as above, any order) compared with the engine, each at its tick, then the engine
	// stepped to max(its tick, `until`). `out` gets [type, piece, tick, outcome, events written] an observation, in
	// the order they were compared (by tick).
	static void observe(Engine &eng, const int64_t *flat, int64_t size, int64_t until, std::vector<int64_t> &out,
			WireStats &st);
	// Every item: [piece, pos in piece, uid, kind, stack] (Engine::build's items).
	static void snapshot(const Engine &eng, std::vector<SnapItem> &out, bool hidden_gap = false);
	// The engine made again over `pieces` at `tick`: the items on `fresh_pieces` from `fresh` only, every other
	// piece's from the engine as it is (an id in `fresh` is taken from wherever else it was).
	static void rebuild_keep(Engine &eng, const std::vector<Piece> &pieces, const std::vector<SnapItem> &fresh,
			const std::vector<int64_t> &fresh_pieces, int64_t tick, WireStats *st = nullptr,
			const std::unordered_set<int64_t> *deferred_unread = nullptr);
	// (M2 step 6) Engine::patch over the changed pieces; 0 patched, 1 the engine made again.
	static int patch_keep(Engine &eng, const std::vector<Piece> &chg, const std::vector<int64_t> &rem,
			const std::vector<SnapItem> &fresh, const std::vector<int64_t> &fresh_pieces, int64_t tick, WireStats *st = nullptr,
			const std::unordered_set<int64_t> *deferred_unread = nullptr);
	// The junction table (set_junctions' records: [unit, side, in0, in1, out0, out1] a side, in the engine's side order).
	static void set_junctions(WireStats &st, const int64_t *flat, int64_t size);
	// A piece's items front first: [uid, kind, stack, pos in piece].
	static void piece_items(const Engine &eng, int64_t piece, std::vector<int64_t> &out);
	// Tracks unresolved provisional UIDs and emits throttled narrow lvl=5 asks once persistent >= st.temp_ttl ticks.
	static void scan_temp_ttl(const Engine &eng, WireStats &st, bool force = false);
};

} // namespace lines_v2
