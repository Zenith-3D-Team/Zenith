// BeltSimNative: client/scripts/world/belt_sim.gd in C++, the same API and the same results item for
// item (belt_items.gd uses it when this extension is loaded). Every rule, comment and order of
// iteration that can decide a result follows belt_sim.gd; read that file for the why.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <map>
#include <unordered_set>
#include <vector>

namespace godot {

class BeltSimNative : public RefCounted {
	GDCLASS(BeltSimNative, RefCounted)

public:
	typedef int64_t i64;

	static const i64 GAP = 64;
	static const i64 SPLIT_BUFFER = 51;
	static const i64 FAR = -1000000000;
	static const i64 WALK = 4096;
	static const i64 MAX_SHIFT_PACKED = 256;
	static const i64 NEVER = i64(1) << 40;

	enum Kind { STRAIGHT = 1, CURVE = 2, UG_VISIBLE = 3, UG_HIDDEN = 4, SPLIT_IN = 5, SPLIT_OUT = 6, LOADER = 7, OTHER = 8 };
	enum Edge { EDGE_RUN_OFF = 0, EDGE_STOP = 1, EDGE_ORACLE = 2 };
	// (handoff) belt_sim.gd's HAND_* and TAKE_REACH.
	enum Hand { HAND_TAKEN = 0, HAND_READ = 1, HAND_NONE = 2, HAND_PUT = 3, HAND_HAD = 4, HAND_NO_LANE = 5 };
	static constexpr i64 TAKE_REACH = 160;
	static constexpr i64 TAKE_REACH_SYNC = 192;

private:
	struct Line {
		int id = 0;
		bool alive = true;
		std::vector<int> lanes;
		std::vector<int> base;
		i64 total = 0;
		i64 s = 8;
		i64 ord = 0;
		bool off = false;
		std::vector<i64> uid;
		std::vector<int32_t> itm;
		std::vector<int32_t> stk;
		std::vector<int32_t> gap;
		i64 f = 0;
		i64 span = 0;
		i64 ft = 0;
		int mode = 0;
		i64 ck = 0;
		i64 due = -1;
		i64 lp = 1;
		i64 lp2_from = i64(1) << 30;
		i64 lp2 = 0;
		i64 bp = 0;
		i64 bp_tick = -1;
		i64 arr = 0;
		i64 arr_tick = -1;
		i64 done_tick = -1;
		std::vector<int32_t> rs;
		std::vector<int32_t> rv;
		bool pr_has = false;
		i64 pr_pos = 0;
		i64 pr_t = 0;
		i64 pr_v = 0;
		std::vector<i64> holds;  // (a set: few items, if any)
		// (gap_walk) After a step at w_tick: the opening left for the lines behind it on the same belt this tick.
		i64 w_grow = 0;
		i64 w_tick = -1;
		// (gap_walk) The line may hold a gap under GAP: set where items are put in or read (_insert, _rebuild, _touched),
		// cleared by a step that finds none, so a line of gaps of GAP and more is not scanned at every step.
		bool sg = true;
		// (--belt-fullsim, draw window) Whether any of its lanes lies in the draw window (with its margin): a line
		// touching none emits no changes (records kept as ever). win_set: worked out for the window in use.
		bool win = true;
		bool win_set = false;

		bool holds_has(i64 u) const;
		void holds_add(i64 u);
		void holds_erase(i64 u);
		i64 find_uid(i64 u) const;
	};

	struct Splitter {
		i64 unit = 0;
		int ins[4] = { -1, -1, -1, -1 };
		int outs[4] = { -1, -1, -1, -1 };
		int out_turn[2] = { -1, -1 };
		int in_turn[2] = { -1, -1 };
		// (split_state) Per side: 1 once a crossing hint set its turns (till then the reset state).
		int taught[2] = { 0, 0 };
		int in_prio = -1;
		int out_prio = -1;
		i64 filter = 0;
		i64 crossed = 0;
		i64 node = 0;
		i64 done_tick = -1;
		int32_t last_extra = -1;
	};

	struct Pending {
		int lane;
		i64 pos;
		i64 uid;
		int32_t item;
		int32_t stack;
		bool hold;
	};

	struct SelfSide {  // a side-load onto the line's own back lane, put in after its step (_put_self_side)
		Line *line;
		i64 uid;
		int32_t item;
		int32_t stack;
		bool held;
		int lane;
		i64 at;
		i64 nn = -1;  // (side_rule) the point N, -1: the old rule
	};

	struct Carried {  // an item a read leaves past its line's back end (_carry_back)
		i64 uid;
		int32_t item;
		int32_t stack;
		i64 over;
	};

	struct QItem {
		i64 tick;
		i64 seq;
		int kind;
		i64 a, b, c, d;
		i64 e = -1;
		std::vector<i64> items;
	};

	// An ordered set of small ints (GDScript's Dictionary used as one keeps insertion order).
	struct OrderedSet {
		std::vector<int> v;
		std::unordered_set<int> s;
		bool add(int x) {
			if (s.insert(x).second) {
				v.push_back(x);
				return true;
			}
			return false;
		}
		bool has(int x) const { return s.count(x) != 0; }
		void clear() {
			v.clear();
			s.clear();
		}
	};

	typedef std::unordered_map<i64, std::vector<int>> Grid;

	// Settings and state seen from GDScript.
	int edge_mode = EDGE_RUN_OFF;
	Dictionary oracle;
	Dictionary given;
	bool emit_changes = true;
	bool ask_on_link = false;
	// (--belt-fullsim, W5a) The draw window: set_draw_window(cx, cy, r, margin) in tiles (Factorio x, y), taken at the next
	// step_to / skip_to (the job's thread; the call itself may come from the main thread between jobs). While on, a line
	// none of whose lanes lies within r + margin of (cx, cy) in x and in y emits no item changes (gone items, mismatches
	// and hands as ever; its records go on as ever, so the simulation is the same either way); a line coming into the
	// window has its items emitted once where they are, moving as their records say. Off (r < 0, the default): as before.
	bool _win_on = false;
	i64 _wx0 = 0, _wx1 = 0, _wy0 = 0, _wy1 = 0;  // the window with its margin (1/256 tile)
	double _win_cx = 0.0, _win_cy = 0.0, _win_r = -1.0, _win_m = 4.0;
	std::mutex _win_mx;
	bool _win_pend = false;
	double _wp_cx = 0.0, _wp_cy = 0.0, _wp_r = -1.0, _wp_m = 4.0;
	i64 n_gated = 0;  // changes not emitted (outside the window)
	i64 n_reemit = 0, n_reemit_lines = 0;  // items emitted again (lines coming into the window)
	i64 n_win_moves = 0;
	void _win_take(bool reemit);
	bool _lane_in_win(int i) const;
	void _line_win(Line *L);
	void _reemit(Line *L);
	bool _gated(int lane) const {
		if (!_win_on || lane < 0 || lane >= (int)l_line.size()) {
			return false;
		}
		const Line *L = _line(l_line[lane]);
		return L != nullptr && L->win_set && !L->win;
	}
	// (W5a) Far first loads quantised: while the window is on, a lane new to the simulation whose meta comes as of a later
	// tick (set_lane_at) and that lies outside the window is made on the next multiple of far_load_quantum ticks (0: as
	// sent), and everything queued for it (reads, checks, holds, puts, its unit's takes and switches) before then waits for
	// that tick too: a job's far first loads come in on few ticks, each relinking once (a relink re-sorts every lane).
	static constexpr i64 WIN_WALK_PAD = 16;
	bool walk_handover = false;
	i64 far_load_quantum = 16;
	i64 n_q_deferred = 0;
	std::unordered_map<i64, i64> _qf_key, _qf_unit;
	std::map<i64, std::vector<i64>> _qf_tick;  // tick -> keys deferred to it
	std::unordered_set<i64> _snap_applied;  // (--belt-walk-handover) lanes whose sl snapshot has been applied
	std::vector<i64> _just_snapped;  // lanes whose first sl snapshot applied since take_loaded_lanes()
	inline void _mark_snap(i64 key) {
		if (walk_handover && _snap_applied.insert(key).second) {
			_just_snapped.push_back(key);
		}
	}
	i64 _q_defer(int kind, i64 a, i64 at) const;
	void _qf_prune(i64 now);
	// (W5a) Correction sizes: each read applied (load_lane, `sl`), how far it moved the items the simulation had, and
	// how many it added or took off; by lanes in the window (0) and out of it (1). Taken while the window is on or
	// correction_stats_on (no effect on the simulation).
	bool correction_stats_on = false;
	static constexpr int CORR_BUCKETS = 6;  // moved 0, <= 1/8 tile, <= 1/2, <= 2, <= 8, more
	struct Corr {
		i64 reads = 0, same = 0, items = 0, moved = 0, added = 0, removed = 0, sum = 0, most = 0;
		i64 b[CORR_BUCKETS] = { 0, 0, 0, 0, 0, 0 };
	};
	Corr _corr[2];
	// (belt_truth.py, --belt-truth-log) Every read applied to a lane (_apply_load): tick, key, why (1 a `bs` read, 2 a
	// splitter input's hold), what came of it (0 changed the lane, 1 the lane already held it, 2 skipped as the same,
	// 3 split timing kept), then the lane's items (uid, place) before and after. No effect on the simulation.
	bool rewrite_log_on = false;
	// (--belt-verify-hud) Count rewrites for the readout (belt_sim.gd's rw_count_on); also with rewrite_log_on or
	// verify_stats_on. Off with all three: a read copies nothing and relinks nothing extra.
	bool rw_count_on = false;
	bool _rw_counting() const { return rewrite_log_on || verify_stats_on || rw_count_on; }
	int _rw_cause = 1;
	std::vector<i64> _rw;
	i64 n_reads_applied = 0;
	i64 n_rewrites = 0;
	i64 n_rewrites_same = 0;
	i64 n_skipped_agreeing = 0;
	void _lane_items(int i, std::vector<i64> &out);
	// --- (belt-predict P7) Verify before apply: the bridge's lane groups' summaries (`gs`) checked at their tick
	// (queue kind 8, a claim), per-lane reads of a verified group that change nothing drawn skipped, whole group reads
	// (`gr`, queue kind 9) swapped on one tick. belt_sim.gd's twin. All off: as before.
	bool verify_groups = false;   // --belt-verify-groups: a Line goes no further than the bridge's group (+ soft cuts)
	bool verify_summary = false;  // --belt-verify-summary: claims compared, agreeing reads skipped
	bool verify_stats_on = false; // --belt-verify-summary-log: the untouched-rewrite count (a scan a read)
	bool verify_lane = false;     // --belt-verify-lane: a grouped lane's read that agrees takes only the ids
	bool verify_exact = false;    // --belt-verify-exact: exact verify-before-apply (1/256 rounding guard only)
	bool exact_gre = false;       // whether exact verify-before-apply may request whole-group reads (`gre`)
	static constexpr i64 EXACT_POS_TOL = 1;
	std::vector<i64> _exact_gre_pend;  // group ids queued for `gre` on partial-line mismatch
	// (--belt-verify-exact) A partial line's read waits for its group's whole read (`gr`) only once the bridge
	// has answered a `gre` (exact_gr_served, set by belt_items.gd on its first `gr`), never for an unsettled group
	// (_vuns), and at most EXACT_WAIT ticks: a read or check that waited is released then (_vx_hold) and applied as
	// without the switch unless a newer read or a group read of its lane came; a lane whose reads kept waiting
	// EXACT_WAIT ticks takes its next read at once (_vx_first). So no read is ever dropped for good.
	bool exact_gr_served = false;
	static constexpr i64 EXACT_WAIT = 30;
	std::multimap<i64, QItem> _vx_hold;  // release tick -> a read / hold / check that waited
	std::unordered_set<i64> _vx_rel;  // seqs of the released items in this batch
	std::unordered_map<i64, i64> _vx_first;  // lane key -> tick its reads first waited
	std::unordered_map<i64, i64> _vx_gr_at;  // lane key -> tick of the newest group read applied to it
	bool _vx_may_wait(i64 key, i64 now);
	void _vx_wait(const QItem &q, i64 now);
	void _vx_group_done(const QItem &q);
	std::unordered_set<i64> _vuns;  // lane keys of unsettled groups (belt_groups.gd): their reads apply as before
	std::vector<i64> _vagree;  // groups whose claim agreed, for take_verify_agrees
	static constexpr i64 VERIFY_PENDING = 6;  // ticks after an event on a group before a mismatch counts
	static constexpr i64 VERIFY_UNTOUCHED = 60;  // a lane with no event this long counts as untouched
	std::unordered_map<i64, std::pair<i64, int>> _vgrp;  // lane key -> (group id, flags)
	std::unordered_map<i64, i64> _vtick;  // lane key -> the tick its group last agreed (or was read whole)
	std::unordered_map<i64, i64> _vevent;  // lane key -> its last put / take / build tick (while verify_summary)
	std::vector<i64> _vmis;  // groups whose claim mismatched, for take_verify_mismatches
	enum VStat { V_AGREE_LIGHT, V_AGREE_FULL, V_MISMATCH, V_LATE, V_PENDING, V_UNKNOWN, V_BY_COUNT, V_BY_HASH, V_BY_POS,
		V_SKIP_READ, V_SKIP_OLD, V_SKIP_CHECK, V_SKIP_HOLD, V_GROUP_APPLIED, V_GROUP_LANES, V_GROUP_CHANGED, V_RW_UNTOUCHED,
		V_RW_ALL, V_READ_APPLIED, V_REMAP, V_REMAP_CONFLICT,
		V_VERIFY_EXACT_OK, V_VERIFY_EXACT_MISMATCH, V_VERIFY_EXACT_PARTIAL_FALLBACK, V_VERIFY_EXACT_WAITED,
		V_VERIFY_EXACT_RELEASED, V_VERIFY_EXACT_RELEASE_DROPPED, V_N };
	i64 _vs[V_N] = {};
	bool _vjoin(int a, int b) const;
	void _vmark(i64 key, i64 t);
	void _vmark_line(int line_id, i64 t);
	bool _vsum(const std::vector<i64> &keys, bool light, i64 &n, i64 &ih, i64 &fp, i64 &h, i64 &step);
	bool _lane_draws_same(int i, const std::vector<i64> &items);
	bool _lane_exact_same(int i, const std::vector<i64> &items);
	void _queue_exact_gre(i64 gid);
	bool _vexact_lane_read(std::vector<QItem> &due, std::vector<uint8_t> &consumed, size_t di, i64 now, int ri);
	bool _vexact_group_read(const QItem &q, i64 now);
	bool _vexact_check(const QItem &q, i64 now, i64 front_uid, i64 back_uid);
	// How lane i differs from read `items` as drawn: 0 the same, 1 the count, 2 a kind or stack, 3 a place by more than
	// a tick's travel (most: the largest place difference, simulation minus game, 1/256).
	int _lane_diff(int i, const std::vector<i64> &items, i64 &most);
	// (verify_stats_on) Per lane: reads that rewrote it, of them untouched (no event in VERIFY_UNTOUCHED), reads taken as
	// agreeing, then the disagreeing reads by what differed first (count, kind, place) and their place difference sum.
	struct VLane {
		i64 rw = 0, untouched = 0, skip = 0, d_count = 0, d_kind = 0, d_pos = 0, pos_sum = 0;
	};
	std::unordered_map<i64, VLane> _vlane;
	bool _lane_check_same(int i, i64 count, i64 front, i64 back);
	bool _vskip(const QItem &q, int i, i64 now);
	bool _vrename(Line *L, int j, i64 nu);
	void _vremap(int i, const std::vector<i64> &items);
	void _apply_claim(const QItem &q, i64 now);
	void _apply_group(const QItem &q, i64 now);
	void _rw_note(i64 key, int i, int result, const std::vector<i64> &before);
	// Off: a head item's change says the step it was given and items leaving a line aren't emitted
	// (the records as before --belt-draw-head-move; belt_sim.gd's head_move).
	bool head_move = true;
	i64 tick = -1;
	i64 n_line_steps = 0;
	// Counts the relinks that worked links out again (the reline-only ones, switched belts, leave next_of
	// as it was): the drawing (BeltDrawNative's later queue) tries its held changes again when it moves.
	i64 links_ver = 0;
	i64 n_shifted = 0;  // (probes) items moved with a read of a lane beside them
	// A read never leaves an item past its line's back end (belt_sim.gd's read_bound); n_past_back: those
	// that went so (probes).
	bool read_bound = true;
	i64 n_past_back = 0;
	i64 n_carried = 0;
	static constexpr int CARRY_HOPS = 8;
	// A read takes off only what the game no longer has between its own items (belt_sim.gd's
	// read_conserve: _rescue, CARRY_HOPS_CONSERVE, no carry onto an input nothing feeds).
	bool read_conserve = true;
	static constexpr int CARRY_HOPS_CONSERVE = 32;
	// A read's items ahead of its own in its line's first lane went on in the game: carried on into the
	// next line (belt_sim.gd's read_forward: _carry_forward); n_forward / n_forward_gone (probes).
	bool read_forward = true;
	// A read that reaches the simulation after its tick moves flowing items on (belt_sim.gd's read_age);
	// n_stale_dropped / n_aged (probes).
	bool read_age = true;
	bool read_age_safe = false;
	bool split_pack_fix = false;
	bool packed_stabilize = false;
	bool pull_fill = false;
	bool split_balance = false;
	std::unordered_set<i64> _batch_reads;
	i64 n_stale_dropped = 0;
	i64 n_aged = 0;
	i64 n_forward = 0;
	i64 n_forward_gone = 0;
	// (side_read, belt-tjunction) A late read of a lane at a side-load (a lane of a line whose front side-loads, or a
	// lane side-loaded onto) puts each item where the game can have it since the read's tick: between where the
	// read had it (stood) and a full step a tick on (flowed), the simulation's own place when that lies between;
	// an item the simulation already put through the side-load that could have got there in time stays put, and
	// the target lane keeps the side items that joined it after the read's tick. Off: read_age as before (a read
	// pulled side items back to the side belt's end and aged a waiting lane as if it flowed).
	// n_side_kept / n_side_clamped (probes).
	bool side_read = true;
	bool side_all = true;
	i64 n_side_kept = 0;
	i64 n_side_clamped = 0;
	// A read's packed-run shift stops at an item outside the lane the shift would bring into it where the
	// read hasn't it; the item stays (belt_sim.gd's shift_keep). Off: it goes, the shift going on past it.
	bool shift_keep = true;
	bool read_skip_same = true;  // belt_sim.gd read_skip_same
	i64 n_same = 0;
	// A read first makes the takes queued for its belt up to TAKE_LEAD ticks on, of the items it hasn't on its
	// lane; a take after a read as of its tick takes the item that read's _rescue moved (belt_sim.gd's
	// take_first: _takes_first, _take_rescued; K9). _takes: unit -> takes not made yet, by seq; _rescued: lane
	// index -> what its last read's _rescue moved.
	bool take_sync = true;
	bool take_first = true;
	static constexpr i64 TAKE_LEAD = 3;
	static constexpr i64 TAKE_LEAD_SYNC = 5;
	static constexpr i64 RESCUE_WINDOW = 60;
	struct PendingTake {
		i64 seq, at, item, left, hx, hy, ins, unc = 0;
		int src = 0;
	};
	std::unordered_map<i64, std::vector<PendingTake>> _takes;
	struct Rescued {
		i64 tick = 0;
		std::vector<i64> uid, pos;
		std::vector<int32_t> itm, stk;
		std::vector<uint8_t> fl;  // (rescue_seen) 1: denied (gone at the read), a late take's still; 2: taken
	};
	std::unordered_map<int, std::vector<Rescued>> _rescued;
	i64 n_take_read = 0;
	i64 n_take_rescued = 0;
	// belt_sim.gd's rescue_seen: a read's _rescue doesn't put an item back into a lane read as of its tick or
	// later without it, nor behind where it was last read (by more than a gap), nor after RESCUE_STRIKES - 1
	// rescues with no read listing it; it goes. _seen: uid -> lane key, tick, place of the newest read listing
	// it; _strikes: uid -> rescues since; l_seen: lane -> its newest read's tick (the batch's too); _read_t: the
	// tick of the read being applied (-1: the sim's).
	bool rescue_seen = true;
	static constexpr i64 RESCUE_STRIKES = 3;
	static constexpr i64 EMPTY_SEEN_TICKS = 120;
	i64 n_rescue_denied = 0;
	struct Seen {
		i64 key, tick, place;
	};
	std::unordered_map<i64, Seen> _seen;
	std::unordered_map<i64, i64> _strikes;
	i64 _read_t = -1;
	void _note_seen(i64 key, i64 t, const std::vector<i64> &items);
	bool _may_rescue(i64 uid, Line *L, int to, i64 at, bool feeder = true, bool empty = false, i64 step = 0);
	void _forget_seen(i64 uid) {
		if (!_seen.empty()) {
			_seen.erase(uid);
		}
		if (!_strikes.empty()) {
			_strikes.erase(uid);
		}
	}
	// belt_sim.gd's take_line (K19): what is queued applied by tick, a tick's takes first; a take of the item
	// its belt's queued read hasn't (_take_known; _qload: lane key -> reads queued, not applied: tick, items).
	bool take_line = true;
	static constexpr i64 TAKE_EVIDENCE = 12;
	// belt_sim.gd's take_edge: a take looks for its item past its belt's front edge too, as far as the lanes
	// ran since the take's tick (and TAKE_LEAD's slack): a late take at the edge found nothing, the next lane's
	// read put the item back at its entry (a phantom).
	bool take_edge = true;
	// belt_sim.gd's ug_guard: a hidden tunnel lane's geometric next is only an underground's visible half, and it
	// never side-loads (with the bridge's next 0 it fed a belt beside its exit).
	bool ug_guard = true;
	// belt_sim.gd's next_named: the lanes' metas name each tunnel's exit (lm next); false: a recording's, no dead end.
	bool next_named = true;
	i64 n_take_known = 0;
	std::unordered_map<i64, std::vector<std::pair<i64, std::vector<i64>>>> _qload;
	i64 _take_known(i64 at, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 ins, i64 unc = 0);
	i64 _take_left(i64 unit, i64 seq, i64 n);
	void _takes_first(int i, const std::vector<i64> &items);
	void _prune_rescued(int i, const std::vector<i64> &items);
	void _note_rescued(int i, Line *L, const std::vector<i64> &P, const std::vector<i64> &before, i64 lo, i64 hi,
			const std::vector<int> &denied, const std::vector<uint8_t> &gone_between, const std::vector<i64> &items);
	i64 _take_rescued(i64 at, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 ins, i64 unc = 0);
	// Splitter inputs the bridge saw stand as their last read left them (`sh`): lane index -> the tick
	// from which their items don't cross into the outputs, until the lane's next read (belt_sim.gd's
	// _in_holds, hold_inputs).
	std::unordered_map<int, i64> _in_holds;
	// (split_wake_held) Splitter inputs whose front item a crossing hint or a timed wait holds: lane -> the tick
	// to try again (asleep there, not until a read wakes them).
	std::unordered_map<int, i64> _sp_retry;
	bool split_wake_held = true;
	// (drop_hold, belt_sim.gd's) A hand's put under GAP behind the item ahead stands till GAP behind it, as the game's;
	// the items it holds: uid -> the tick held.
	bool drop_hold = true;
	// (pred_sv_place, belt_sim.gd's) A check naming the game's item puts it at the game's place; one saying nothing was
	// put (pos PRED_SV_NONE) removes the prediction at once (on by default).
	bool pred_sv_place = true;
	static constexpr i64 PRED_SV_NONE = -2;
	// (side_cut, belt_sim.gd's) A side-loaded item onto a line not stepped yet this tick cuts in ahead of the items behind
	// the point, which stand till GAP behind it (_hold_drop); off: an item up to 61 behind put it behind that item.
	bool side_cut = true;
	int side_cut_margin = 1;
	// (gap_walk, side_rule, side_limit: belt_sim.gd's, where they are described) A line moves by the game's walk from
	// its front (a gap under GAP opens, a step of opening a line a tick) and the hold rules no longer act; a side-loaded
	// item's place by the game's rule; its limit 63 past the point. All off: as before.
	bool gap_walk = false;
	bool side_rule = false;
	bool side_limit = false;
	// (belt_sim.gd's walk_age, split_state, split_reset, where they are described.) A late read aged by the walk; a
	// splitter side's turns as the game keeps them, the wait rules of split_wake not applied, a lone crossing in the
	// hints setting both, sides the rules don't settle marked (split_unpredicted); the reset state in oracle mode too.
	bool walk_age = true;
	bool walk_fix = false;
	bool split_state = false;
	bool split_reset = false;
	bool split_quiet = false;
	bool _split_rules() const { return split_state || split_quiet; }
	struct SqSide {
		bool settled = false;
		int32_t hints = 0;
		i64 last_hint_t = -1;
		i64 settled_at = -1;
		i64 ask_until = -1;
	};
	struct SqVerify {
		i64 t = -1;
		std::vector<i64> o0;
		std::vector<i64> o1;
		i64 in0 = 0;
		i64 in1 = 0;
	};
	std::unordered_map<i64, SqSide> _sq;  // unit * 2 + side
	std::map<i64, std::vector<SqVerify>> _sq_chk;  // unit * 2 + side
	i64 n_sq_hints = 0;
	i64 n_sq_settled_ev = 0;
	i64 n_sq_verified_ok = 0;
	i64 n_sq_mismatch = 0;
	i64 n_sq_bre = 0;
	static const int UNPRED_PRIO = 1;
	static const int UNPRED_WAITED = 2;
	static const int UNPRED_EMPTY = 4;
	static const int UNPRED_ASSUMED = 8;
	static const int UNPRED_TTL = 16;
	struct Unpred {
		i64 until[3] = { -1000000, -1000000, -1000000 };
		i64 n[3] = { 0, 0, 0 };
	};
	std::unordered_map<i64, Unpred> _unpred;  // unit * 2 + side
	struct SxGroup {
		i64 t = 0;
		std::vector<i64> outs[2];
		i64 in0 = 0;
		i64 in1 = 0;
		i64 pt = -1;  // the tick of the hints before
		std::unordered_set<i64> pouts;
		i64 pin0 = 0;
		i64 pin1 = 0;
		bool done = false;
	};
	std::unordered_map<i64, SxGroup> _sxg;
	std::unordered_map<i64, std::vector<i64>> _sxq;  // [tick, uid, output half, input half or -1] * n
	struct SxpIn {
		i64 t = 0;
		i64 uid = 0;
		int half = 0;
	};
	std::unordered_map<i64, SxpIn> _sxp_in;
	i64 n_taught = 0;
	i64 n_taught_changed = 0;
	i64 _run_len = 0;
	void _flag(i64 hk, int r, i64 until);
	bool _marked(i64 hk, i64 t) const;
	int _run_end(Line *X, bool empty_only);
	void _teach(Splitter *sp, int side, i64 t);
	void _lone(i64 hk, SxGroup &g);
	void _set_turns(Splitter *sp, int side, int ot, int it);
	int _on_input(const Splitter *sp, int side, i64 uid);
	void _clear_split_quiet();
	void _erase_splitter_side(i64 hk);
	void _lane_uids(int i, std::vector<i64> &out) const;
	void _sq_trigger_bre(const Splitter *sp, int side, i64 now);
	void _sq_lane_bre(int i, i64 eval_t = -1);
	void _check_sq_hints(i64 t);
	// (side_ask, belt_sim.gd's) A side item's join is told (take_changes' side_ask: its lane and the next) so the client asks
	// for them, and a read of a flowing line side-loaded onto puts its items where they flowed to since (none could have
	// stood); off: between the read's place and that, the simulation's own kept (a join a step off stayed so till a splitter).
	bool side_ask = true;  // (how far behind the point an item must be to be cut in ahead of)
	std::unordered_map<i64, i64> _drop_held;
	static constexpr i64 DROP_HOLD_MAX = 600;
	static constexpr i64 DROP_OWN_UID0 = (i64)1 << 40;  // (belt_items.gd's own stand-ins: never held)
	// (gap_walk) Whether item i of line A or the one in front of it is one of belt_items.gd's own stand-ins: the
	// walk opens no gap for one (the game's item is not there yet), as drop_hold held none.
	static bool _own_gap(const Line *A, i64 i) {
		return A->uid[(size_t)i] >= DROP_OWN_UID0 || (i > 0 && A->uid[(size_t)i - 1] >= DROP_OWN_UID0);
	}
	void _hold_drop(i64 uid);
	bool _drop_hold_on(Line *A, i64 t);
	// (--belt-verify-predict) belt_sim.gd's PRED_* / PE_* / PG_* and _pred (uid -> [key, item, stack, want, put tick,
	// flags, first absent tick]), _pred_keep ([uid, key, pos, item, stack]), pred_events (5 ints an event).
	static constexpr i64 PRED_UID0 = (i64)1 << 36;
	static constexpr i64 PRED_GAP = 64;
	static constexpr i64 PRED_HOLD_MAX = 600;
	static constexpr i64 PRED_TOL = 16;
	static constexpr i64 PRED_FAR = 128;
	enum { PE_PUT = 1, PE_SAME = 2, PE_MOVED = 3, PE_LATE = 4, PE_GONE = 5, PE_ABSENT = 6, PE_LEFT = 7 };
	enum { PG_ABSENT = 1, PG_DOUBLE = 2, PG_NO_LANE = 3, PG_NO_ROOM = 4 };
	struct Pred {
		i64 key, item, stack, want, put, flags, absent_t;
	};
	std::map<i64, Pred> _pred;  // (ordered by uid: the events' order as GDScript's insertion order, uids rising)
	std::vector<std::array<i64, 5>> _pred_keep;
	std::vector<i64> pred_events;
	void _pred_ev(i64 uid, i64 kind, i64 t, i64 a, i64 b);
	void _pred_put(i64 at, i64 key, i64 uid, i64 item, i64 stack, i64 pos, i64 want);
	void _pred_swap(i64 prov, i64 guid);
	void _pred_read(i64 key, i64 t, const std::vector<i64> &items);
	void _pred_after_read();
	void _pred_sv(i64 uid, i64 guid, i64 gpos, i64 at);
	i64 _pred_pos(i64 uid);
	// (--belt-verify-mach, belt-predict P5) belt_sim.gd's PE_TAKEN.. / TN_* / UT_* / TAKE_*, _pred_took (tag -> [uid, item,
	// stack, key, lane pos, neighbour uid, its lane pos, tick]) and _pred_cancel, queue kinds 10 and 11.
	enum { PE_TAKEN = 8, PE_TAKE_NONE = 9, PE_UNTAKE = 10 };
	enum { TN_EMPTY = 1, TN_READ = 2, TN_NO_LANE = 3, TN_CANCEL = 4, TN_UNSURE = 5 };
	bool take_rule_old = false;  // (belt_sim.gd's: the first take rule, --belt-verify-mach-rule=old)
	enum { UT_NONE = 0, UT_IN_PLACE = 1, UT_MOVED = 2, UT_BACK = 3 };
	static constexpr i64 TAKE_DEEP = 4;
	static constexpr i64 TAKE_SLACK = 4;
	std::map<i64, std::array<i64, 8>> _pred_took;
	std::unordered_set<i64> _pred_cancel;
	void _pred_take(i64 at, i64 key, i64 tag, i64 item);
	void _pred_untake(i64 tag, i64 guid);
	// (--belt-verify-loader, belt-predict P4 client half) belt_sim.gd's LDR_* and loaders as running sources: _ldr
	// (lane-1 key -> [kind, item, run, last sv tick, skipped]) in _ldr_keys' order (GDScript's insertion order), _ldr_ring
	// ([tick, uid lane 1, uid lane 2] * LDR_RING), ldr_n [puts, takes, adopted, misses]; queue kind 12.
	static constexpr i64 LDR_UID0 = PRED_UID0 + ((i64)1 << 35);
	static constexpr i64 LDR_PACK = 64;
	static constexpr i64 LDR_TOP_GAP = 8;
	static constexpr i64 LDR_TAKE = 40;
	static constexpr i64 LDR_RING = 32;
	static constexpr i64 LDR_NONE = -((i64)1 << 30);
	std::unordered_map<i64, std::array<i64, 5>> _ldr;
	std::vector<i64> _ldr_keys;
	std::unordered_map<i64, std::vector<i64>> _ldr_ring;
	i64 _ldr_seq = 0;
	i64 ldr_n[4] = { 0, 0, 0, 0 };
	void _loader_step(i64 t);
	i64 _ldr_newest(int i, int nx);
	void _ldr_fill(i64 key, std::array<i64, 5> &e, i64 t);
	void _ldr_drain(i64 key, i64 t);
	void _ldr_note(i64 key, i64 t, i64 a, i64 b);
	void _ldr_sv(i64 key, i64 n, i64 g1, i64 g2, i64 at);
	void _ldr_read(i64 key, i64 t, const std::vector<i64> &items);
	void _ldr_check_ids(i64 fu, i64 front_uid, i64 bu, i64 back_uid);
	// (--belt-verify-hand, G4a) Inserters by the hand: provisional puts from HSW_UID0 (between PRED_UID0 and LDR_UID0).
	static constexpr i64 HSW_UID0 = PRED_UID0 + ((i64)1 << 34);
	static constexpr i64 HAND_HOLD_MAX = 600;
	bool verify_hand = false;
	struct HswIns {
		i64 px = 0, py = 0, dx = 0, dy = 0, belt_stack = 1;
	};
	struct HswSwing {
		i64 seq = 0, unit = 0, item = 0, rem = 0, quality = 0, belt = 0, line = 0, place = -1;
		i64 start_tick = 0, land_tick = 0, since = 0, key = 0, p = -1;
		bool resolved = false, placed_first = false, retried = false, voided = false;
		std::vector<i64> prov_uids;
	};
	std::unordered_map<i64, HswIns> _hsw_ins;
	std::unordered_map<i64, HswSwing> _hsw_swings;
	std::unordered_map<i64, std::pair<i64, i64>> _hsw_prov;  // uid -> {unit, put_tick}
	std::vector<std::array<i64, 5>> _hsw_keep;  // [uid, key, pos, item, stack]
	std::unordered_map<i64, i64> _hsw_ie_live;  // unit -> live_tick
	i64 _hsw_next_seq = 0;
	i64 _hsw_next_uid = 0;
	i64 _hsw_stats[7] = { 0, 0, 0, 0, 0, 0, 0 };  // swings, held, blocked, landed, gone, swaps, ie_dropped
	bool _hsw_resolve(HswSwing &sw);
	void _hsw_put(i64 unit, i64 seq);
	void _hsw_revoke(i64 uid);
	void _hsw_swap(i64 prov, i64 guid);
	void _hsw_read(i64 key, i64 t, const std::vector<i64> &items);
	void _hsw_after_read();
	void _hsw_check_ids(i64 &fu, i64 front_uid, i64 &bu, i64 back_uid, int first_j, int last_j);
	bool hold_inputs = true;
	static constexpr i64 HOLD_TTL = 16;
	bool splitter_fix = true;
	bool same_line_swap = true;
	bool pc_splitter_only = true;
	bool load_hold = true;
	static constexpr i64 FRONTIER_HOLD_TICKS = 30;
	bool loading_hold = false;
	bool loading_wave = false;
	i64 n_held = 0;
	// split_wake: a splitter side that let an item through a tick or two ago (three, while its other
	// output moves) takes its turn before the belts that start moving this tick (belt_sim.gd's
	// split_wake): _ob1/_ob2 each output's hindmost item's position in it at the end of the tick before
	// and the one before that (-1 none), _side_x unit * 2 + side -> the tick an item last crossed there.
	bool split_wake = true;
	std::unordered_map<int, i64> _ob1, _ob2;
	std::unordered_map<i64, i64> _side_x;
	// split_wake_r4 (belt_sim.gd's): R&D's wait rule; _ib1/_ib2 each splitter input's line's front and back
	// as one number (-1 none) at the end of the tick before and the one before that, _side_in unit * 2 +
	// side -> the input half that last crossed there.
	bool split_wake_r4 = true;
	std::unordered_map<int, i64> _ib1, _ib2;
	std::unordered_map<i64, int> _side_in;
	i64 _lane_sig(int lane, i64 t);
	i64 _out_back(int o, i64 t);
	bool _r4_wait(const Splitter *sp, int side, int o, int l0, i64 t);
	i64 n_woke = 0;
	i64 n_drop_hold = 0;
	i64 n_side_cut = 0;
	i64 n_side_ask = 0;
	i64 n_side_read = 0;
	i64 n_side_read_wide = 0;
	i64 n_side_keep_joined = 0;
	i64 n_load_hold = 0;
	// split_hints (belt_sim.gd's): the bridge's crossing hints (`bs.sx`), unit * 2 + side -> [tick, out0, out1, in0,
	// in1] * n by tick; an item a hint has at an input's front waits, one it has as an output's last item crosses
	// there. split_reconcile: a splitter lane's read that differs only by the crossings' timing (or a lane's lag)
	// isn't applied (_split_timing); _sx_batch the batch's splitter reads, uid -> (lane key, tick).
	bool split_hints = true;
	bool split_reconcile = true;
	static constexpr int SX_STRIDE = 5;
	static constexpr i64 SX_SWEEP = 600;
	std::unordered_map<i64, std::vector<i64>> _sx;
	i64 _sx_sweep = -1;
	std::unordered_map<i64, std::pair<i64, i64>> _sx_batch;
	i64 n_hint_held = 0;
	i64 n_hint_steered = 0;
	// split_packed (belt_sim.gd's, --belt-sim-split-packed): the bridge's packed rows (`bs.sx` with out0 -1, /f3d-bs
	// sx_packed) for a side with no hints: unit * 2 + side -> [heard, open0, open1, (uid, until) * n]; an item a row has
	// at an input's front (open) doesn't cross, nor one a later row moved off it until its `until` (the row's since).
	bool split_packed = true;
	std::unordered_map<i64, std::vector<i64>> _sxp;
	static constexpr i64 SXP_TTL = 1800;
	static constexpr i64 SXP_RETRY = 60;
	static constexpr i64 SXP_OPEN = (i64)1 << 60;
	i64 n_packed_held = 0;
	i64 n_packed_rows = 0;
	i64 _sxp_sweep = -1;
	i64 _packed_for(i64 hk, i64 t, i64 uid, bool &managed);
	i64 n_reconciled = 0;
	static int _hint_for(const std::vector<i64> &a, i64 t, i64 uid);
	static i64 _hint_end(const std::vector<i64> &a, i64 t, i64 uid);
	bool _split_timing(int i, Line *L, const std::vector<i64> &items, i64 lo, i64 hi);
	void _note_outputs();
	static constexpr int TURN_FOLLOW = 8;
	i64 prof[8] = { 0, 0, 0, 0, 0, 0, 0, 0 };
	bool profile = false;
	i64 step_us[2] = { 0, 0 };
	// (profile) The queue's work: usec applying loads, checks and the rest; loads applied, loads that found the
	// lane exactly as read (a no-op in effect), line items walked by loads.
	i64 q_us[3] = { 0, 0, 0 };
	i64 q_loads = 0, q_loads_same = 0, q_load_n = 0;
	i64 load_us[8] = { 0, 0, 0, 0, 0, 0, 0, 0 };  // (profile) _apply_load by part
	i64 why_tick[10] = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
	i64 us_relink = 0;
	i64 us_queue = 0;
	i64 us_step = 0;
	Dictionary why_mark;  // (probes) what marked lanes for relinking: name -> count
	String _marking;

	// Lanes.
	std::unordered_map<i64, int> _key_idx;
	std::vector<i64> l_key, l_seq, l_xnext;
	std::vector<int32_t> l_kind, l_len, l_step, l_extra, l_x0, l_y0, l_x1, l_y1;
	std::vector<int32_t> l_xm, l_ym;  // (handoff) its middle (line position length / 2)
	std::vector<i64> l_read;  // (handoff) the tick of its newest read applied (-1 none)
	std::vector<i64> l_load_tick;  // (load_hold) sim tick when the lane was created / recreated (-1 none)
	std::vector<i64> l_seen;  // (rescue_seen) the tick of its newest read, applied or in the batch (-1 none)
	std::vector<i64> l_empty;  // (rescue_seen) newest tick read/checked empty (-1 none or seen non-empty since)
	std::vector<int32_t> l_next, l_side, l_side_at, l_sp0, l_sp1, l_line, l_base, l_lpos, l_run;
	std::vector<uint8_t> l_off, l_alive;
	std::vector<std::vector<int>> l_feeders, l_sideins;
	std::vector<int> _free_lanes;
	i64 _seq = 0;
	Grid _entry_grid, _side_grid, _exit_grid;
	std::unordered_map<i64, std::vector<int>> _xnext_wait;
	std::unordered_set<i64> _units_off;
	// Lanes leading out of what the bridge sends (lm next < 0), and their walls: [tick, front uid (0:
	// none), position], oldest first (belt_sim.gd's _out_keys, _walls).
	std::unordered_set<i64> _out_keys;
	// (dead_walls) A lane leading nowhere here that the bridge didn't say leads out is walled by its
	// reads too (belt_sim.gd dead_walls, _dead_end, _walled).
	bool dead_walls = false;
	static constexpr int DEAD_KEEP = 4;  // (dead_walls) walls a lane not leading out keeps
	bool _dead_end(i64 key) const;
	bool _walled(i64 key) const;
	struct Wall {
		i64 tick, uid, pos;
	};
	std::unordered_map<i64, std::vector<Wall>> _walls;
	std::unordered_map<i64, Wall> _dead_last;  // (dead_walls) a lane's last read: [tick, front uid, position]
	const Wall *_wall_at(i64 key, i64 t);
	bool _wall_settled(i64 key, i64 t) const;

	// Splitters (unit -> its state; node-based, so pointers stay valid while the unit stays).
	std::unordered_map<i64, Splitter> _splitters;

	// Lines.
	std::vector<std::unique_ptr<Line>> _lines;
	std::vector<int> _free_lines;
	std::unordered_map<i64, int> _uid_line;
	// (turn_id) belt_sim.gd's _num: each item's number along its run, set when it first comes into a line (_number).
	std::unordered_map<i64, i64> _num;
	i64 _num_next = 0;
	static constexpr i64 NUMS = (i64)1 << 20;
	std::unordered_map<i64, std::vector<int>> _bucket;
	std::vector<i64> _heap;
	i64 _cur_t = -1;
	i64 _cur_ord = -1;
	bool _in_step = false;

	std::vector<int> _dirty_v;
	std::vector<uint8_t> _dirty_f;
	OrderedSet _relines;  // lanes whose lines are made again (switched off or on: no link changes)
	bool _dirty_any = false;
	bool _split_dirty = false;
	bool _order_dirty = false;
	std::vector<int> _lane_pos;
	bool _run_dirty = false;
	std::vector<Pending> _pending;
	// Queued by the tick they apply at: _apply_queue once scanned (and moved) the whole queue every tick
	// (thousands of lane reads queued for later ticks during a first load). Same order as before: due
	// items by seq. (us_queue, mostly applying the reads, went from 25.3 to 23.2-23.8 s of a 90 s join
	// at -62,-26.)
	std::map<i64, std::vector<QItem>> _queue;
	i64 _qseq = 0;

	// Output.
	std::vector<i64> out_uid, out_key, out_tick, out_gone, out_mismatch;
	std::vector<i64> out_side_ask;  // (side_ask) lanes a side item just joined, and the lane after: asked for (`bre`)
	std::vector<i64> out_split_ask;  // (split_quiet) splitter lane keys to ask for (`bre`) on verification mismatch
	std::vector<int32_t> out_mismatch_n;  // per mismatch: 1 the count differed (or a lane linked up), 0 places or ids only
	std::vector<i64> out_gone_tick;  // the tick each item went on
	std::vector<int32_t> out_gone_at;  // the changes before it (in out_uid)
	std::vector<int32_t> out_gone_why;  // (--belt-verify-keep) 1: a take the game made (_take_one, take_item); 0: the simulation's own
	std::vector<int32_t> out_item, out_stack, out_pos, out_speed, out_reach, out_run;
	std::vector<i64> out_num;  // (turn_id) the item's number (_num; -1 none)
	// (handoff: take_at, put_at) What each inserter's take or put did (belt_sim.gd's out_hand_*).
	std::vector<i64> out_hand_uid, out_hand_tick, out_hand_ins, out_hand_key;
	std::vector<int32_t> out_hand_pos, out_hand_why;
	i64 n_hand[6] = { 0, 0, 0, 0, 0, 0 };
	double _pj_pos = 0.0;
	double _pj_d2 = 0.0;
	double _pj_qx = 0.0;
	double _pj_qy = 0.0;
	void _apply_take(i64 at, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 ins, i64 unc = 0, int src = 0);
	struct TakeCand {
		double d2;
		i64 uid;
		int32_t stk;
		int lane;
		i64 pos;
		i64 raw_pos = 0;
		int src = -1;  // (_take_rescued) the record's lane
	};
	std::vector<TakeCand> _tc;  // belt_sim.gd's _tc_u, _tc_s, _tc_l, _tc_p
	int _tc_lane = -1;
	i64 _take_cands(i64 at, i64 unit, i64 item, i64 hx, i64 hy, bool ignore_read = false, i64 unc = 0);
	void _apply_put(i64 at, i64 key, i64 uid, i64 item, i64 stack, i64 pos, i64 ins);
	void _project(int i, double hx, double hy);
	void _take_one(i64 uid, i64 at, int why = 1);
	void _hand_out(i64 uid, i64 at, i64 ins, i64 key, i64 pos, int why);
	// (--belt-sim-hand-dedup, G4a) 600-tick put uid and spatial take deduplication.
	bool hand_dedup = false;
	static constexpr i64 HAND_DEDUP_TTL = 600;
	struct TakeSeen {
		i64 tick = 0;
		int src = 0;  // 0 = ie / take_at, 1 = hsw_take
	};
	std::unordered_map<i64, i64> _put_seen;
	std::unordered_map<i64, TakeSeen> _take_seen;
	i64 _hand_dedup_sweep = -1;
	void _sweep_hand_dedup();

	std::vector<int> _seg_i, _seg_v;
	i64 _ah_new = 0;
	i64 _ah_old = 0;
	i64 _ah_grow = 0;  // (gap_walk) the opening the line in front has left this tick
	bool _still = false;
	i64 _sp_newpos = 0;

	// Scratch for _step_line.
	std::vector<int32_t> _hp, _hm, _hn;
	std::vector<uint8_t> _keep;
	std::vector<i64> _new_head;
	std::vector<int> _idx_keep;
	std::vector<int32_t> _nrs, _nrv;  // (records being rebuilt: swapped with a line's)
	std::vector<SelfSide> _self_side;
	// (side_read) Tick each item went through a side-load onto its target lane (pruned as it grows).
	std::unordered_map<i64, i64> _side_joined;
	bool _side_read_fix(int i, Line *L, const std::vector<i64> &in, std::vector<i64> &out);
	void _side_keep_joined(int i, Line *L, const std::vector<i64> &in, std::vector<i64> &out);

	// Scratch for lane_fronts / lane_fronts_batch.
	std::vector<int> _lf_lines;
	std::vector<std::vector<int>> _lf_buckets;
	std::vector<i64> _lf_first, _lf_fv, _lf_cnt, _lf_mv, _lf_mvv, _lf_fu, _lf_num;

	// Scratch for _apply_load (A8).
	struct ReadIdx {
		std::vector<i64> uids;
		std::vector<int> pos;
		std::unordered_map<i64, std::pair<int, int>> big_map;
		bool use_map = false;

		void reset(const std::vector<i64> &items) {
			size_t nl = items.size() / 4;
			uids.clear();
			pos.clear();
			big_map.clear();
			use_map = nl > 32;
			if (use_map) {
				big_map.reserve(nl * 2);
				for (size_t k = 0; k < nl; k++) {
					big_map[items[k * 4]] = { -1, (int)k };
				}
			} else {
				uids.resize(nl);
				pos.assign(nl, -1);
				for (size_t k = 0; k < nl; k++) {
					uids[k] = items[k * 4];
				}
			}
		}

		bool has_uid(i64 u) const {
			if (use_map) {
				return big_map.count(u) != 0;
			}
			for (size_t k = 0; k < uids.size(); k++) {
				if (uids[k] == u) {
					return true;
				}
			}
			return false;
		}

		void set_pos(i64 u, int j) {
			if (use_map) {
				auto it = big_map.find(u);
				if (it != big_map.end()) {
					it->second.first = j;
				}
				return;
			}
			for (size_t k = 0; k < uids.size(); k++) {
				if (uids[k] == u) {
					pos[k] = j;
				}
			}
		}

		int find_pos(i64 u) const {
			if (use_map) {
				auto it = big_map.find(u);
				return it == big_map.end() ? -1 : it->second.first;
			}
			for (size_t k = 0; k < uids.size(); k++) {
				if (uids[k] == u) {
					return pos[k];
				}
			}
			return -1;
		}

		int find_item_k(i64 u) const {
			if (use_map) {
				auto it = big_map.find(u);
				return it == big_map.end() ? -1 : it->second.second;
			}
			for (int k = (int)uids.size() - 1; k >= 0; k--) {
				if (uids[k] == u) {
					return k;
				}
			}
			return -1;
		}
	};

	struct LoadScratch {
		ReadIdx ridx;
		std::vector<i64> P, before, U, Q, drop, crowded, so_nf, sp_gp, sp_dj, displaced_uid, rw_before, rw_after;
		std::vector<int32_t> RV, I, S, V, displaced_itm, displaced_stk;
		std::vector<uint8_t> gone_between, fwd_j, kept_f, sp_has_gp, sp_has_dj, so_gone;
		std::vector<int> between, denied, ahead, keep, drop_j, pulled_j, adj_ins, sp_front, sp_back, pb_moved, so_order, rb_order;
		std::unordered_set<i64> swapped_drop;
		std::vector<std::pair<i64, int>> sp_cnt;
		std::vector<Carried> past, fwd, carry;
	};
	LoadScratch _ls;
	void _swap_num(i64 u, i64 du);
	bool _line_connects_to(const Line *src, int dst_id);
	bool _is_adjacent_line(const Line *a, const Line *b);
	bool _fed_by_splitter(const Line *L) const;

	// Native bs body decode scratch + splitter input last reads (A7).
	std::unordered_map<i64, std::vector<i64>> _last_read;
	std::vector<i64> _bs_sl_buf, _bs_sh_buf, _bs_ew_buf, _bs_pc_buf, _bs_pu_buf, _bs_of_buf, _bs_item_buf;
	std::unordered_map<i64, std::pair<i64, i64>> _bs_pu_map;

	// --- queue
	void _enqueue(i64 at_tick, int kind, i64 a, i64 b, i64 c, i64 d, const std::vector<i64> *items, i64 e = -1);
	void _apply_queue(i64 now);
	void _apply_load(i64 key, const std::vector<i64> &items);
	void _apply_hold(i64 key, const std::vector<i64> &items);
	bool _lane_is(int i, const std::vector<i64> &items);
	// Items a read set this tick: another read at the same tick doesn't move them (_shift_packed).
	std::unordered_set<i64> _fresh;
	i64 _fresh_tick = -1;
	static const i64 PACK_SLACK = 8;
	void _shift_packed(Line *L, std::vector<i64> &P, std::vector<int32_t> &RV,
			const ReadIdx &idx, const std::vector<i64> &items, i64 lo, i64 hi, std::vector<int> &out_between);
	void _turns_from_read(int o, const std::vector<i64> &items);
	void _space_out(std::vector<i64> &U, std::vector<int32_t> &I, std::vector<int32_t> &S,
			std::vector<i64> &Q, std::vector<int32_t> &V, i64 bound, std::vector<Carried> &past,
			std::vector<i64> &out_crowded);
	void _carry_back(int z, std::vector<Carried> &ex, int origin);
	int _carry_input(int o);
	void _carry_forward(int l0, const std::vector<Carried> &ex);
	bool _forward_split(Splitter *sp, int l0, i64 uid, i64 item, i64 stk, i64 over);
	void _rescue(int i, Line *L, std::vector<i64> &P, std::vector<int32_t> &RV, const ReadIdx &idx,
			const std::vector<i64> &items, i64 lo, i64 hi, std::vector<uint8_t> &skip, std::vector<int> &out_denied);
	void _push_back(Line *L, std::vector<i64> &P, std::vector<int32_t> &RV,
			const ReadIdx &idx, const std::vector<i64> &items, i64 lo, i64 hi, std::vector<int> &out_between);
	i64 _stays_at(const std::vector<i64> &P, const std::vector<uint8_t> &has_gp, const std::vector<i64> &gp, int j,
			i64 lo, i64 hi) const;
	bool _stabilize_packed_read(int i, Line *L, const std::vector<i64> &items, i64 lo, i64 hi);
	void _rebuild(Line *L, std::vector<i64> &U, std::vector<int32_t> &I, std::vector<int32_t> &S,
			std::vector<i64> &Q, std::vector<int32_t> &V);
	void _apply_check(i64 key, i64 count, i64 front, i64 back, i64 front_uid, i64 back_uid);
	void _apply_off(i64 unit, bool off);

	// --- lanes and topology
	static i64 _unit(i64 key) { return (key - 1) >> 3; }
	static i64 _floordiv(i64 a, i64 b);
	static i64 _cell(i64 x, i64 y) { return (i64)(((uint64_t)x << 32) ^ (uint64_t)(uint32_t)y); }
	int _lane_index(i64 key) const;
	bool _line_has_in(const Line *L, i64 lo, i64 hi) const;
	int _new_lane();
	void _grid_add(int i);
	void _grid_remove(int i);
	void _wait_remove(int i);
	void _mark(int i);
	void _mark_near(int i);
	void _unlink(int i);
	static bool _near(i64 ax, i64 ay, i64 bx, i64 by);
	bool _ug_back_half(int i) const;
	bool _tunnel_leads_on(int h) const;
	void _link(int a);
	static i64 _round_half_even(double x);
	void _build_splitters();
	void _split_inputs_of(int out_lane, std::vector<int> &r);
	void _relink();
	void _reline();
	i64 _min_gap(Line *A);
	bool _short_gap(Line *A, i64 n);
	void _dissolve_line(int id);
	bool _joinable(int a, int b);
	void _build_lines();
	Line *_new_line();
	void _append_sorted_build(Line *L, i64 pos, i64 uid, i64 item, i64 stack);
	void _order();
	void _runs();

	// --- stepping
	Line *_line(int id) const { return (id >= 0 && id < (int)_lines.size()) ? _lines[id].get() : nullptr; }
	// belt_sim.gd's `_lines[l_line[x]]` where it doesn't check for -1: GDScript would read the last line
	// (every alive lane has a line after _build_lines, so it shouldn't happen; kept the same if it does).
	Line *_lneg(int id) const { return _line(id < 0 ? id + (int)_lines.size() : id); }
	void _set_due(Line *L, i64 d);
	void _wake(Line *L);
	void _heap_push(i64 v);
	i64 _heap_pop();
	void _step_tick();
	void _step_input(int lane, i64 t);
	void _step_side(Splitter *sp, int side, i64 t);
	void _trim_out(size_t n, size_t ng);
	void _materialize(Line *L, i64 t);
	i64 _back_at(Line *L, i64 t);
	bool _done(Line *X, i64 t);
	int _ahead(Line *A, i64 t);
	bool _is_sidesplit(int l0);
	bool _is_load_held(const Line *A, i64 t) const;
	void _step_line(Line *A, i64 t);
	void _wake_waiting(Line *A);
	bool _split_outs_asleep(int in_lane);
	bool _asleep(int lane);
	void _seg_push(int i, int v);
	i64 _tail(Line *A, i64 i0, i64 m, i64 n_eff);
	i64 _next_loose(Line *A, i64 from, i64 lim);
	void _compact_head(Line *A, int h, const std::vector<int> &idx_keep, const std::vector<i64> &new_head,
			i64 tail_first_new, i64 n_eff);
	void _transfer(Line *A, int k, int nx, i64 new_pos, i64 old_pos, i64 t);
	bool _side_put(Line *A, int k, int l0, i64 new_pos, i64 t);
	i64 _side_at(Line *X, int b, i64 at, bool cut = false, i64 nn = -1);
	void _side_insert(Line *X, int b, i64 at, i64 u, i64 item, i64 stack, bool held, i64 t);
	void _put_self_side(Line *A, i64 t);
	bool _split_put(Line *A, int k, int l0, i64 new_pos, i64 t, int h);
	bool _fallback_ok(Line *A, int k, int l0, int prio, int h, i64 t);
	bool _lane_has_items(int x, i64 t);
	int _insert(Line *X, i64 pos, i64 uid, i64 item, i64 stack, int rv);
	void _remove_at(Line *X, int j);
	void _touched(Line *L);
	void _schedule(Line *A, i64 t);
	void _enter_mode(Line *A, i64 t, int mode, i64 ck);
	void _promise(Line *A, i64 t);
	void _wake_readers(Line *A, bool worse, int depth);
	void _wake_one(int id, bool worse, int depth);

	// --- records (output)
	void _gone(i64 uid, int why = 0);
	void _number(Line *L, int j);
	void _number_all(Line *L);
	void _set_num(i64 u, i64 n);
	void _emit_one(i64 uid, i64 item, i64 stack, int lane, i64 pos, i64 t, i64 v, i64 line_pos);
	int _lane_at(Line *L, i64 pos);
	void _rec_append(Line *X, int v);
	int _rec_index(Line *X, i64 j);
	void _rec_insert(Line *X, int j, int v);
	void _rec_remove(Line *X, int j);
	void _rec_set_one(Line *X, int j, int v);
	void _rec_norm(Line *X);
	void _emit_head(Line *A, i64 t, int h);
	void _emit_left(Line *A, int k, i64 t);
	void _emit_tail(Line *A, i64 t, int hk);
	void _rec_set_range(Line *X, int a, int b, int v);
	void _emit_pattern(Line *A, i64 t, int v);
	void _emit_pattern2(Line *A, i64 t, i64 ck);
	void _emit_range_if(Line *A, i64 t, i64 a, i64 b, i64 v);

	bool _oracle_get(i64 uid, i64 &key, i64 &pos) const;

protected:
	static void _bind_methods();

public:
	void set_lane(i64 key, i64 kind, i64 length, i64 step, Vector2i p0, Vector2i pm, Vector2i p1, i64 extra, i64 next_key);
	void set_lane_at(i64 at_tick, i64 key, i64 kind, i64 length, i64 step, Vector2i p0, Vector2i pm, Vector2i p1, i64 extra,
			i64 next_key, bool out_edge);
	void drop_lane(i64 key);
	void load_lane_raw(i64 key, i64 at_tick, const i64 *ptr, size_t n);
	void load_lane(i64 key, i64 at_tick, const PackedInt64Array &items);
	void check_lane(i64 key, i64 at_tick, i64 count, i64 front, i64 back, i64 front_uid, i64 back_uid);
	void set_out_edge(i64 key, bool on);
	void set_wall(i64 key, i64 at_tick, i64 uid, i64 pos);
	void hold_input_raw(i64 key, i64 at_tick, const std::vector<i64> &items);
	void hold_input(i64 key, i64 at_tick, const PackedInt64Array &items);
	Dictionary apply_bs_body(const Variant &sl_v, const Variant &sh_v, const Variant &ew_v, const Variant &pc_v,
			const Variant &pu_v, const Variant &of_v, i64 msg_tick, Object *lattice_obj, const Dictionary &removed_keys,
			bool ask_unknown, bool hold, i64 oracle_max);
	void set_off(i64 unit, bool off, i64 at_tick);
	void set_load_state(bool hold_all, bool wave);
	void step_to(i64 to_tick);
	void skip_to(i64 to_tick);
	i64 run_of(i64 key);
	void put_item(i64 key, i64 uid, i64 item, i64 stack, i64 pos);
	void take_item(i64 uid, bool gone);
	void take_at(i64 at_tick, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 inserter, i64 unc = 0);
	void put_at(i64 at_tick, i64 key, i64 uid, i64 item, i64 stack, i64 pos, i64 inserter);
	void take_uid_at(i64 at_tick, i64 uid);
	// (--belt-verify-predict, belt-predict P3) belt_sim.gd's predicted puts: queue kinds 8 (the put) and 9 (its check).
	void pred_put_at(i64 at_tick, i64 key, i64 uid, i64 item, i64 stack, i64 pos);
	void pred_sv_at(i64 at_tick, i64 uid, i64 guid, i64 gpos);
	PackedInt64Array pred_take_events();
	i64 pred_count() const { return (i64)_pred.size(); }
	void pred_take_at(i64 at_tick, i64 key, i64 tag, i64 item);
	void pred_take_cancel(i64 tag);
	void pred_untake_at(i64 at_tick, i64 tag, i64 guid);
	void pred_take_sure(i64 uid);
	i64 pred_took_count() const { return (i64)_pred_took.size(); }
	void loader_set(i64 key, i64 kind, i64 item, bool run);
	void loader_clear(i64 key);
	void loader_sv_at(i64 at_tick, i64 key, i64 n, i64 guid1, i64 guid2);
	PackedInt64Array loader_stats() const;
	i64 loader_count() const { return (i64)_ldr.size(); }
	// (--belt-verify-hand, G4a) Hand swing forecasts & Rules 1-7.
	void set_inserter(i64 unit, i64 px, i64 py, i64 dx, i64 dy, i64 belt_stack = 1);
	void drop_inserter(i64 unit);
	void hsw_swing(i64 at_tick, i64 unit, i64 item, i64 count, i64 quality, i64 ticks, i64 belt, i64 line, i64 place, i64 since);
	void hsw_take(i64 at_tick, i64 unit, i64 item, i64 count, i64 belt, i64 line, i64 place, i64 ticks);
	void hsw_blocked(i64 at_tick, i64 unit);
	void hsw_landed(i64 at_tick, i64 unit, i64 item, i64 count, i64 belt);
	void hsw_gone(i64 at_tick, i64 unit);
	void hsw_note_ie(i64 unit, i64 at_tick, bool gone, i64 key, i64 duid, i64 item);
	Dictionary hsw_stats() const;
	PackedInt64Array peek_take(i64 at_tick, i64 unit, i64 item, i64 n, i64 hx, i64 hy, i64 unc = 0);
	PackedInt64Array get_n_hand() const;
	void set_n_hand(const PackedInt64Array &a);
	Dictionary take_changes();
	i64 next_of(i64 key);
	bool leads_on(i64 key);
	PackedInt32Array lane_summary(i64 key);
	PackedInt32Array lane_count_front(i64 key);
	PackedInt64Array lane_items(i64 key) const;
	Array items_state();
	PackedInt32Array lane_fronts(const PackedInt64Array &keys, int speed_of = 0);
	void lane_fronts_batch(const PackedInt64Array &keys, bool want_nums, int creep_mode,
			PackedInt32Array &out_fronts, PackedInt32Array &out_nums, PackedInt32Array &out_lane_v);
	PackedInt32Array lane_tails(const PackedInt64Array &keys, int need);
	Dictionary stats();
	// (--belt-fullsim, W5a) See _win_on, far_load_quantum and Corr above.
	void set_draw_window(double cx, double cy, double r, double margin = 4.0);
	Dictionary get_draw_window();
	bool lane_in_window(i64 key) const;
	PackedInt32Array lanes_in_window(const PackedInt64Array &keys) const;
	// 1 the lane is in the window, 0 out of it, -1 no such lane (BeltDrawNative's far asks); 1 for every lane while off.
	int lane_window(i64 key) const;
	bool line_emits(i64 key) const;
	bool window_on() const { return _win_on; }
	Dictionary correction_stats(bool reset = false);
	void set_far_load_quantum(i64 v) { far_load_quantum = v < 0 ? 0 : v; }
	i64 get_far_load_quantum() const { return far_load_quantum; }
	void set_walk_handover(bool v) {
		walk_handover = v;
		if (!v) {
			_snap_applied.clear();
			_just_snapped.clear();
		}
	}
	bool get_walk_handover() const { return walk_handover; }
	bool has_snapshot(i64 key) const { return _snap_applied.count(key) > 0; }
	PackedInt64Array take_loaded_lanes();
	void set_correction_stats_on(bool v) { correction_stats_on = v; }
	bool get_correction_stats_on() const { return correction_stats_on; }
	void set_rewrite_log_on(bool v) { rewrite_log_on = v; _rw.clear(); }
	bool get_rewrite_log_on() const { return rewrite_log_on; }
	void set_n_reads_applied(i64 v) { n_reads_applied = v; }
	i64 get_n_reads_applied() const { return n_reads_applied; }
	void set_n_rewrites(i64 v) { n_rewrites = v; }
	i64 get_n_rewrites() const { return n_rewrites; }
	void set_n_rewrites_same(i64 v) { n_rewrites_same = v; }
	i64 get_n_rewrites_same() const { return n_rewrites_same; }
	void set_n_skipped_agreeing(i64 v) { n_skipped_agreeing = v; }
	i64 get_n_skipped_agreeing() const { return n_skipped_agreeing; }
	PackedInt64Array take_rewrites();
	// (belt-predict P7) See verify_groups above.
	void set_verify_groups(bool v);
	bool get_verify_groups() const { return verify_groups; }
	void set_verify_summary(bool v) { verify_summary = v; if (!v) { _vtick.clear(); _vevent.clear(); } }
	bool get_verify_summary() const { return verify_summary; }
	void set_verify_stats_on(bool v) { verify_stats_on = v; }
	bool get_verify_stats_on() const { return verify_stats_on; }
	void set_rw_count_on(bool v) { rw_count_on = v; }
	bool get_rw_count_on() const { return rw_count_on; }
	void set_lane_group(i64 key, i64 gid, i64 flags);
	void set_verify_lane(bool v) { verify_lane = v; }
	bool get_verify_lane() const { return verify_lane; }
	void set_verify_exact(bool v) { verify_exact = v; }
	bool get_verify_exact() const { return verify_exact; }
	void set_exact_gre(bool v) { exact_gre = v; }
	bool get_exact_gre() const { return exact_gre; }
	void set_exact_gr_served(bool v) { exact_gr_served = v; }
	bool get_exact_gr_served() const { return exact_gr_served; }
	i64 exact_waiting() const { return (i64)_vx_hold.size(); }
	PackedInt64Array take_exact_gre();
	void set_lanes_unsettled(const PackedInt64Array &keys, bool on);
	PackedInt64Array take_verify_agrees();
	PackedInt64Array lane_verify_counts(bool reset = false);
	void add_claim(i64 at_tick, i64 gid, i64 count, i64 fpos, i64 hash, const PackedInt64Array &keys, i64 id_hash = -1);
	void load_group(i64 at_tick, i64 gid, const PackedInt64Array &lanes);
	PackedInt64Array group_summary(const PackedInt64Array &keys, bool light);
	PackedInt64Array take_verify_mismatches();
	Dictionary verify_stats(bool reset = false);
	i64 verified_at(i64 key) const;
	PackedInt64Array line_lanes(i64 key);
	void mark_split_holds();
	Dictionary debug_links();
	Dictionary debug_item(i64 uid);

	void set_edge_mode(int v) { edge_mode = v; }
	int get_edge_mode() const { return edge_mode; }
	void set_oracle(const Dictionary &d) { oracle = d; }
	Dictionary get_oracle() const { return oracle; }
	void set_given(const Dictionary &d) { given = d; }
	Dictionary get_given() const { return given; }
	void set_emit_changes(bool v) { emit_changes = v; }
	bool get_emit_changes() const { return emit_changes; }
	void set_ask_on_link(bool v) { ask_on_link = v; }
	bool get_ask_on_link() const { return ask_on_link; }
	void set_head_move(bool v) { head_move = v; }
	bool get_head_move() const { return head_move; }
	void set_tick(i64 v) { tick = v; }
	i64 get_tick() const { return tick; }
	void set_n_shifted(i64 v) { n_shifted = v; }
	i64 get_n_shifted() const { return n_shifted; }
	void set_read_bound(bool v) { read_bound = v; }
	bool get_read_bound() const { return read_bound; }
	void set_read_conserve(bool v) { read_conserve = v; }
	bool get_read_conserve() const { return read_conserve; }
	void set_read_forward(bool v) { read_forward = v; }
	bool get_read_forward() const { return read_forward; }
	void set_read_age(bool v) { read_age = v; }
	bool get_read_age() const { return read_age; }
	void set_n_stale_dropped(i64 v) { n_stale_dropped = v; }
	i64 get_n_stale_dropped() const { return n_stale_dropped; }
	void set_n_aged(i64 v) { n_aged = v; }
	void set_side_read(bool v) { side_read = v; }
	// (side_glide) The key of the lane `key` side-loads onto, 0: none (BeltDrawNative's hand-over glide).
	i64 side_of(i64 key) const {
		int i = _lane_index(key);
		return (i < 0 || l_side[i] < 0) ? 0 : l_key[l_side[i]];
	}
	bool get_side_read() const { return side_read; }
	void set_n_side_kept(i64 v) { n_side_kept = v; }
	i64 get_n_side_kept() const { return n_side_kept; }
	void set_n_side_clamped(i64 v) { n_side_clamped = v; }
	i64 get_n_side_clamped() const { return n_side_clamped; }
	i64 get_n_aged() const { return n_aged; }
	void set_n_forward(i64 v) { n_forward = v; }
	i64 get_n_forward() const { return n_forward; }
	void set_n_forward_gone(i64 v) { n_forward_gone = v; }
	i64 get_n_forward_gone() const { return n_forward_gone; }
	void set_shift_keep(bool v) { shift_keep = v; }
	bool get_shift_keep() const { return shift_keep; }
	void set_read_skip_same(bool v) { read_skip_same = v; }
	bool get_read_skip_same() const { return read_skip_same; }
	void set_n_same(i64 v) { n_same = v; }
	i64 get_n_same() const { return n_same; }
	void set_take_sync(bool v) { take_sync = v; }
	bool get_take_sync() const { return take_sync; }
	void set_splitter_fix(bool v) { splitter_fix = v; }
	bool get_splitter_fix() const { return splitter_fix; }
	void set_split_wake_held(bool v) { split_wake_held = v; }
	bool get_split_wake_held() const { return split_wake_held; }
	void set_drop_hold(bool v) { drop_hold = v; }
	void set_gap_walk(bool v) { gap_walk = v; }
	bool get_gap_walk() const { return gap_walk; }
	void set_side_rule(bool v) { side_rule = v; }
	bool get_side_rule() const { return side_rule; }
	void set_side_limit(bool v) { side_limit = v; }
	bool get_side_limit() const { return side_limit; }
	void set_walk_age(bool v) { walk_age = v; }
	bool get_walk_age() const { return walk_age; }
	void set_walk_fix(bool v) { walk_fix = v; }
	bool get_walk_fix() const { return walk_fix; }
	void set_split_state(bool v) { split_state = v; }
	bool get_split_state() const { return split_state; }
	void set_split_reset(bool v) { split_reset = v; }
	bool get_split_reset() const { return split_reset; }
	void set_split_quiet(bool v);
	bool get_split_quiet() const { return split_quiet; }
	void set_n_taught(i64 v) { n_taught = v; }
	i64 get_n_taught() const { return n_taught; }
	void set_n_taught_changed(i64 v) { n_taught_changed = v; }
	i64 get_n_taught_changed() const { return n_taught_changed; }
	int split_unpredicted(i64 unit, i64 side);
	Dictionary split_unpredicted_counts();
	int split_unpredicted_lane(i64 key);
	void set_pred_sv_place(bool v) { pred_sv_place = v; }
	bool get_pred_sv_place() const { return pred_sv_place; }
	void set_take_rule_old(bool v) { take_rule_old = v; }
	bool get_take_rule_old() const { return take_rule_old; }
	void set_side_cut(bool v) { side_cut = v; }
	bool get_side_cut() const { return side_cut; }
	void set_side_cut_margin(int v) { side_cut_margin = v; }
	int get_side_cut_margin() const { return side_cut_margin; }
	void set_side_ask(bool v) { side_ask = v; }
	bool get_side_ask() const { return side_ask; }
	bool get_drop_hold() const { return drop_hold; }
	void set_same_line_swap(bool v) { same_line_swap = v; }
	bool get_same_line_swap() const { return same_line_swap; }
	void set_pc_splitter_only(bool v) { pc_splitter_only = v; }
	bool get_pc_splitter_only() const { return pc_splitter_only; }
	void set_load_hold(bool v) { load_hold = v; }
	bool get_load_hold() const { return load_hold; }
	void set_take_first(bool v) { take_first = v; }
	bool get_take_first() const { return take_first; }
	void set_n_take_read(i64 v) { n_take_read = v; }
	i64 get_n_take_read() const { return n_take_read; }
	void set_n_take_rescued(i64 v) { n_take_rescued = v; }
	i64 get_n_take_rescued() const { return n_take_rescued; }
	void set_take_line(bool v) { take_line = v; }
	bool get_take_line() const { return take_line; }
	void set_rescue_seen(bool v) { rescue_seen = v; }
	bool get_rescue_seen() const { return rescue_seen; }
	void set_n_rescue_denied(i64 v) { n_rescue_denied = v; }
	i64 get_n_rescue_denied() const { return n_rescue_denied; }
	void set_take_edge(bool v) { take_edge = v; }
	bool get_take_edge() const { return take_edge; }
	void set_ug_guard(bool v) { ug_guard = v; }
	bool get_ug_guard() const { return ug_guard; }
	void set_next_named(bool v) { next_named = v; }
	bool get_next_named() const { return next_named; }
	void set_n_take_known(i64 v) { n_take_known = v; }
	i64 get_n_take_known() const { return n_take_known; }
	void set_split_wake(bool v) { split_wake = v; }
	bool get_split_wake() const { return split_wake; }
	void set_split_wake_r4(bool v) { split_wake_r4 = v; }
	bool get_split_wake_r4() const { return split_wake_r4; }
	void set_n_woke(i64 v) { n_woke = v; }
	i64 get_n_woke() const { return n_woke; }
	void set_n_drop_hold(i64 v) { n_drop_hold = v; }
	i64 get_n_drop_hold() const { return n_drop_hold; }
	void set_n_side_cut(i64 v) { n_side_cut = v; }
	i64 get_n_side_cut() const { return n_side_cut; }
	void set_n_side_ask(i64 v) { n_side_ask = v; }
	i64 get_n_side_ask() const { return n_side_ask; }
	void set_n_side_read(i64 v) { n_side_read = v; }
	i64 get_n_side_read() const { return n_side_read; }
	void set_n_side_read_wide(i64 v) { n_side_read_wide = v; }
	i64 get_n_side_read_wide() const { return n_side_read_wide; }
	void set_n_side_keep_joined(i64 v) { n_side_keep_joined = v; }
	i64 get_n_side_keep_joined() const { return n_side_keep_joined; }
	void set_n_load_hold(i64 v) { n_load_hold = v; }
	i64 get_n_load_hold() const { return n_load_hold; }
	void add_split_hint(i64 unit, i64 side, i64 at_tick, i64 out0, i64 out1, i64 in0, i64 in1);
	void add_split_packed(i64 unit, i64 side, i64 at_tick, i64 since, i64 in0, i64 in1);
	void set_split_packed(bool v) {
		split_packed = v;
		if (!v) {
			_sxp.clear();
		}
	}
	bool get_split_packed() const { return split_packed; }
	void set_n_packed_held(i64 v) { n_packed_held = v; }
	i64 get_n_packed_held() const { return n_packed_held; }
	void set_n_packed_rows(i64 v) { n_packed_rows = v; }
	i64 get_n_packed_rows() const { return n_packed_rows; }
	void set_split_hints(bool v) { split_hints = v; }
	bool get_split_hints() const { return split_hints; }
	void set_split_reconcile(bool v) { split_reconcile = v; }
	bool get_split_reconcile() const { return split_reconcile; }
	void set_n_hint_held(i64 v) { n_hint_held = v; }
	i64 get_n_hint_held() const { return n_hint_held; }
	void set_n_hint_steered(i64 v) { n_hint_steered = v; }
	i64 get_n_hint_steered() const { return n_hint_steered; }
	void set_n_reconciled(i64 v) { n_reconciled = v; }
	i64 get_n_reconciled() const { return n_reconciled; }
	void set_hold_inputs(bool v) { hold_inputs = v; }
	bool get_hold_inputs() const { return hold_inputs; }
	void set_dead_walls(bool v) { dead_walls = v; }
	bool get_dead_walls() const { return dead_walls; }
	void set_n_held(i64 v) { n_held = v; }
	i64 get_n_held() const { return n_held; }
	void set_n_past_back(i64 v) { n_past_back = v; }
	i64 get_n_past_back() const { return n_past_back; }
	void set_n_carried(i64 v) { n_carried = v; }
	i64 get_n_carried() const { return n_carried; }
	void set_n_line_steps(i64 v) { n_line_steps = v; }
	i64 get_n_line_steps() const { return n_line_steps; }
	void set_profile(bool v) { profile = v; }
	bool get_profile() const { return profile; }
	PackedInt64Array get_prof() const;
	void set_prof(const PackedInt64Array &a);
	PackedInt64Array get_step_us() const;
	PackedInt64Array get_why_tick() const;
	void set_why_tick(const PackedInt64Array &a);
	i64 get_links_ver() const { return links_ver; }
	void set_links_ver(i64 v) { links_ver = v; }
	// Whether the next relink will work links out again (lanes changed since): next_of may then answer
	// otherwise than it did.
	bool links_pending() const { return _dirty_any && !_dirty_v.empty(); }
	bool has_uid(i64 uid) const { return _uid_line.count(uid) != 0; }
	bool is_split_out_or_next(i64 key) const;
	bool is_lane_empty(i64 key) const;
	bool is_lane_packed_one_kind(i64 key) const;
	PackedInt32Array lanes_packed_one_kind(const PackedInt64Array &keys) const;
	void set_read_age_safe(bool v) { read_age_safe = v; }
	bool get_read_age_safe() const { return read_age_safe; }
	void set_split_pack_fix(bool v) { split_pack_fix = v; }
	bool get_split_pack_fix() const { return split_pack_fix; }
	void set_packed_stabilize(bool v) { packed_stabilize = v; }
	bool get_packed_stabilize() const { return packed_stabilize; }
	void set_hand_dedup(bool v) {
		hand_dedup = v;
		if (!v) {
			_put_seen.clear();
			_take_seen.clear();
			_hand_dedup_sweep = -1;
		}
	}
	bool get_hand_dedup() const { return hand_dedup; }
	void set_verify_hand(bool v) {
		verify_hand = v;
		if (!v) {
			_hsw_ins.clear();
			_hsw_swings.clear();
			_hsw_prov.clear();
			_hsw_keep.clear();
			_hsw_ie_live.clear();
			_hsw_next_seq = 0;
		}
	}
	bool get_verify_hand() const { return verify_hand; }
	void set_pull_fill(bool v) { pull_fill = v; }
	bool get_pull_fill() const { return pull_fill; }
	void set_split_balance(bool v) { split_balance = v; }
	bool get_split_balance() const { return split_balance; }
	i64 get_us_relink() const { return us_relink; }
	void set_us_relink(i64 v) { us_relink = v; }
	i64 get_us_queue() const { return us_queue; }
	void set_us_queue(i64 v) { us_queue = v; }
	i64 get_us_step() const { return us_step; }
	void set_us_step(i64 v) { us_step = v; }
	Dictionary get_why_mark() const { return why_mark; }
	void set_why_mark(const Dictionary &d) { why_mark = d; }
	void set_step_us(const PackedInt64Array &a);

	BeltSimNative();
};

} // namespace godot
