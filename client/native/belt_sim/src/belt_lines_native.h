#pragma once
// BeltLinesNative: the Lines engine (v2, lines_v2.h) bound for GDScript, for tests only so far (milestone 1
// step 1: no drawing, nothing of the client uses it). GPL-3.0 like the rest of Zenith.
//
// Flat arrays throughout:
//   pieces  [key, length, speed, next_key (-1 none), end (lines_v2::EndKind), shape (lines_v2::Shape)] a piece
//   items   [piece_key, pos in the piece (0 = its front), uid, kind, stack] an item
// tests/belt_lines_v2_test.gd and tests/belt_lines_v2_replay.gd use it.

#include "lines_v2.h"
#include "lines_v2_wire.h"
#include "native_sampler.h"

#include <array>
#include <atomic>
#include <condition_variable>
#include <deque>
#include <memory>
#include <cstdio>
#include <string>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>

namespace godot {

class BeltLinesDrawNative;
class BeltLaneRouterNative;

class BeltLinesNative : public RefCounted {
	GDCLASS(BeltLinesNative, RefCounted)

	lines_v2::Engine eng;
	lines_v2::WireStats wst;
	// (schedule() type 3, --belt-v2-drill-fix=place) checks older than the rewind window: renamed where ours was
	int64_t drill_fix_late = 0;

	// (--belt-v2-async, PROGRESS.md#belt-v2-m1 round 4) observe_wire_async() hands an update to a worker thread; every
	// other method waits for it first (sync()), so callers see the same engine as with observe(). Only the main thread
	// queues jobs, so after busy() says false the engine stays still until it queues the next.
	struct WirePart {
		int64_t k = 0;
		std::vector<int64_t> dl, lg, gh;
		std::vector<int64_t> gh_obs;
		std::vector<int64_t> sl, gr, ew, pc, pu, pf, sx, sh, sp;
	};
	struct Job {
		std::vector<WirePart> parts;
		int64_t until = 0;
		BeltLinesDrawNative *cap = nullptr; // (set_capture) captured into on the worker after the observing
		std::vector<int64_t> sched, spots; // (schedule_async) applied on the worker before the observing
		bool has_spots = false;
		// (patch_async) an update that changes v2's lanes: job_sync() instead of job_obs()
		bool sync = false;
		bool flush = false; // (schedule_async with the worker idle) only its puts and spots, then the capture
		int ef_count = 0; // (--belt-v2-ef-hold-obs) ef batches in a standalone flush job (counted in ef_pending_)
		std::vector<int64_t> s_obs, s_chg, s_rm, s_fresh, s_more, s_cand, s_junc;
		std::vector<uint8_t> s_chg_stop;
		int s_fresh_stride = 5;
		bool s_has_junc = false, s_snap = false;
	};
	mutable std::mutex q_mx_;
	mutable std::condition_variable q_cv_;
	std::thread worker_;
	std::deque<Job> jobs_;
	mutable std::deque<Job> staged_; // (set_defer) queued here until kick()
	bool defer_ = false;
	uint64_t cap_id_ = 0; // (set_capture) the drawing's ObjectID
	int pending_ = 0;        // jobs queued or running
	bool stop_ = false;
	bool async_used_ = false; // (no locking at all until the first async job)
	std::deque<std::vector<int64_t>> results_q_;
	mutable std::vector<int64_t> pre_sched_, pre_spots_; // (schedule_async) for the next job, or the next sync()
	mutable bool pre_has_spots_ = false;
	mutable int pre_ef_count_ = 0;
	bool lockfree_status_ = true;
	mutable std::atomic<int> busy_n_{ 0 };       // tracks pending_ + int(staged_.size())
	mutable std::atomic<int> staged_n_{ 0 };     // tracks int(staged_.size())
	mutable std::atomic<bool> has_pre_{ false }; // tracks !pre_sched_.empty() || pre_has_spots_
	mutable std::atomic<int> ef_pending_{ 0 };   // (--belt-v2-ef-hold-obs) ef flush jobs pending on worker (not pre_sched_)
	std::atomic<bool> ef_no_cap_{ true };        // (--belt-v2-ef-no-cap) skip capture_from on background/ef flush jobs
	std::atomic<bool> ef_handback_seed_{ true }; // (--belt-v2-ef-handback-seed) seed front_seen.tick on ef -2 handback (ticks > 0)
	std::atomic<int64_t> ledger_breaks_a_{ 0 };
	std::deque<int64_t> gre_q_; // [gid, tick] pairs queued on verify_hrun() failure (protected by q_mx_)
	mutable std::vector<lines_v2::SplitDiagRow> split_diag_snap_;
	void refresh_split_diag_snap() const;
	int64_t hrun_checked_ = 0, hrun_passed_ = 0, hrun_failed_ = 0, hrun_gre_queued_ = 0;
	mutable std::atomic<bool> has_gre_{ false };
	mutable std::unordered_map<int64_t, lines_v2::GroupDef> lg_groups_;
	mutable std::unordered_map<int64_t, int64_t> lg_lane_to_gid_;

	struct HswPut {
		uint64_t uid = 0;
		int64_t put_t = 0;
	};
	struct HswIns {
		int64_t px = 0, py = 0, dx = 0, dy = 0, belt_stack = 1, last_tick = 0;
	};
	struct HswSwing {
		uint64_t seq = 0;
		int64_t unit = 0, item = 0, rem = 0, quality = 0, belt = 0, line = 0, place = 0;
		int64_t start_tick = 0, land_tick = 0, since = 0, drop_key = -1, drop_pos = -1;
		bool voided = false;
		std::vector<HswPut> prov_puts;
	};
	std::unordered_map<int64_t, HswIns> hsw_ins_;
	bool hsw_take_side_ = true, hsw_put_side_ = false;
	std::unordered_map<int64_t, int64_t> hsw_ins_stack_;
	std::unordered_map<int64_t, HswSwing> hsw_swings_;
	std::unordered_map<int64_t, int64_t> hsw_ie_live_;
	uint64_t hsw_next_uid_ = 0;
	uint64_t hsw_next_seq_ = 0;
	int64_t hsw_swings_n_ = 0, hsw_takes_n_ = 0, hsw_puts_n_ = 0, hsw_blocked_n_ = 0, hsw_landed_n_ = 0,
			hsw_gone_n_ = 0, hsw_revoked_n_ = 0, hsw_skipped_n_ = 0;

	void ingest_lg_part(int64_t k, const std::vector<int64_t> &dl, const std::vector<int64_t> &lg) const;
	bool is_group_v2_owned(int64_t gid, const BeltLaneRouterNative *rt) const;
	void append_gh_obs(const std::vector<int64_t> &gh, const BeltLaneRouterNative *rt,
			const std::unordered_set<int64_t> *snap_keys, std::vector<int64_t> &obs) const;
	void record_hrun_outcomes(const std::vector<int64_t> &out);
	static void hsw_hand_lanes(const BeltLaneRouterNative *rt, const HswIns &ins, int64_t belt, bool put, int64_t &near_key, int64_t &far_key);
	bool hsw_resolve_drop(const BeltLaneRouterNative *rt, int64_t unit, int64_t belt, int64_t line, int64_t place,
			int64_t &out_key, int64_t &out_pos) const;
	void hsw_resolve_take(const BeltLaneRouterNative *rt, int64_t unit, int64_t belt, int64_t line,
			int64_t &out_k1, int64_t &out_k2) const;
	void hsw_prune(int64_t prune_tick);
	void sync_status_locked() const {
		busy_n_.store(pending_ + int(staged_.size()), std::memory_order_release);
		staged_n_.store(int(staged_.size()), std::memory_order_release);
		has_pre_.store(!pre_sched_.empty() || pre_has_spots_, std::memory_order_release);
	}
	std::atomic<int64_t> debug_key_{ -1 };
	int64_t tally_[13] = {};
	bool tally_dirty_ = false;
	std::atomic<bool> has_counts_{ false };
	std::deque<std::vector<int64_t>> differ_q_;
	std::deque<std::vector<int64_t>> check_same_q_;
	// The wire's requests for lanes, handed over with each job's results (--belt-v2-asks-each-job; under q_mx_): taken
	// from `wst` itself only while the worker was idle, they piled up for minutes on a big base and went out all at once.
	static constexpr size_t ASKS_WAITING_MAX = 4096;
	bool asks_each_job_ = true;
	std::vector<int64_t> asks_q_;
	std::vector<std::pair<int64_t, uint8_t>> asks_leveled_q_;
	void hand_over_asks_locked();
	int64_t last_until_ = 0;
	mutable int64_t sched_dropped_ = 0, sched_async_ = 0;
	int schedule_now(const int64_t *flat, int64_t n, bool batch = false);
	void put_spots_now(const int64_t *flat, int64_t n);
	void schedule_async_raw(const std::vector<int64_t> &flat, const std::vector<int64_t> &spots, bool has_spots, bool allow_flush = true);
	std::atomic<int64_t> done_tick_{ 0 };
	int64_t jobs_done_ = 0, job_us_ = 0, ledger_breaks_ = 0, job_pre_us_ = 0, job_obs_us_ = 0, job_cap_us_ = 0;
	mutable int64_t waits_ = 0, wait_us_ = 0;
	void sync() const;
	void worker_loop();
	struct JobObsPfEntry {
		int64_t tick, total, mid_pos, hash;
	};
	mutable std::unordered_map<int64_t, std::deque<std::pair<int64_t, int64_t>>> job_obs_ids_;
	mutable std::unordered_map<int64_t, std::vector<JobObsPfEntry>> job_obs_pf_map_;
	std::atomic<bool> ledger_check_{ false };
	void job_obs(const Job &j, std::vector<int64_t> &obs) const;
	void job_sync(const Job &j, std::vector<int64_t> &out);
	void set_junctions_now(const int64_t *flat, int64_t n);
	std::deque<std::vector<int64_t>> sync_res_q_;
	int64_t sync_jobs_ = 0, flush_jobs_ = 0;
	mutable int64_t applies_ = 0, apply_us_ = 0, lin_n_ = 0, lin_sync_us_ = 0, lin_us_ = 0;
	bool flush_jobs_on_ = true;

	// Adapter collect + fresh + demote + drill scheduler state (moved from belt_v2_adapter.gd)
	struct FreshItemRun {
		int64_t t = 0;
		std::vector<int64_t> items; // [key, pos, uid, kind, stack] x N
	};
	struct FreshEntry {
		FreshItemRun main;
		std::vector<FreshItemRun> more;
	};
	std::vector<int64_t> collect_obs_;
	std::unordered_set<int64_t> collect_has_sl_;
	std::vector<int64_t> collect_fresh_order_;
	std::unordered_map<int64_t, FreshEntry> collect_fresh_;
	std::unordered_map<int64_t, String> qu_map_;
	std::unordered_map<uint64_t, int64_t> sp_map_;
	std::vector<int64_t> demote_lm_, demote_sl_, demote_qu_uids_;
	std::vector<String> demote_qu_vals_;

	struct SrcRec {
		int64_t f[9] = {};
	};
	std::vector<int64_t> src_order_;
	std::unordered_map<int64_t, SrcRec> src_;
	std::unordered_map<int64_t, std::vector<std::pair<int64_t, int64_t>>> src_put_;
	std::unordered_map<int64_t, int64_t> src_last_;
	std::unordered_map<int64_t, std::vector<int64_t>> src_seen_;
	std::unordered_map<int64_t, int64_t> src_spot_;
	bool spots_dirty_ = false;
	Array sched_log_;
	int64_t spot_of(int64_t id, const SrcRec &r, bool drill_spot_learn) const;
	void learn_spot(int64_t id, int64_t pos);
	PackedInt64Array lines_in_raw(const int64_t *keys, const float *xs, const float *ys, int64_t n,
			double sx, double sy, double r) const;
	Array prep_fresh_exec(BeltLaneRouterNative *rt, int64_t k, bool snap_tick, int load_reask,
			const int64_t *only_keys, size_t only_n, bool has_only, std::vector<int64_t> &reask_pairs,
			std::unordered_set<int64_t> *def_keys = nullptr);

protected:
	static void _bind_methods();

public:
	BeltLinesNative();
	~BeltLinesNative();
	// (C++ only: BeltLinesDrawNative reads the engine, never changes it.)
	const lines_v2::Engine &core() const { return eng; }
	int build(const PackedInt64Array &pieces, const PackedInt64Array &items, int64_t tick);
	void set_window(int w);
	void set_sleep(bool on);
	void set_scoped_replay(bool on);
	int window() const;
	int64_t tick() const;
	bool put(int64_t tick, int64_t piece, int pos, int64_t uid, int kind, int stack, int64_t spoil_tick = 0);
	bool put_once(int64_t tick, int64_t piece, int pos, int64_t uid, int kind, int stack, int64_t spoil_tick = 0);
	bool take(int64_t tick, int64_t uid, int64_t piece_hint);
	bool set_piece_stopped(int64_t tick, int64_t piece, bool stopped);
	bool piece_stopped(int64_t piece) const;
	void set_spoil_protos(const PackedInt64Array &flat);
	void schedule_stops(int64_t tick, Object *router_obj, bool async_on);
	int schedule(const PackedInt64Array &flat);
	// (edge flow, --belt-v2-edge-flow) EV_SINK on `piece`'s line at `tick` (mode 0 hold, 1 free, 2 let `amount` go), as
	// schedule()'s record 8; own > 0: the wire leaves the lane's holds to these till that tick, -1: back to the wire
	int sink(int64_t tick, int64_t piece, int mode, int amount, int64_t own);
	// (tests) [sink_free, sink_budget, owned until or -1] of the line whose front piece is `piece`; [] when none
	PackedInt64Array sink_state(int64_t piece);
	// (round 12, --belt-v2-sched-async) the drill schedule without waiting for the worker: queued with the next
	// update's job (or applied at once when the worker is idle); spots replace the put spots when has_spots
	void schedule_async(const PackedInt64Array &flat, const PackedInt64Array &spots, bool has_spots);
	// the engine's tick once every queued update is done (the last queued `until`; the engine's tick when idle)
	int64_t tick_queued() const;
	// (round 13, --belt-v2-sync-async) the adapter's sync update (observe, junctions, fresh reads, patch) on the worker
	void patch_async(const PackedInt64Array &obs, int64_t until, const PackedInt64Array &chg, const PackedInt64Array &removed,
			const PackedInt64Array &fresh, const PackedInt64Array &more, const PackedInt64Array &cand,
			const PackedInt64Array &junctions, bool has_junctions, bool snap_tick);
	// per patch_async job done: [patch result, line count, n, n pieces new to the engine with no read]
	PackedInt64Array take_sync_results();
	// (--belt-v2-sched-flush=off: round 12) schedule_async with the worker idle applies at once on the caller's thread
	void set_flush_jobs(bool on) { flush_jobs_on_ = on; }
	// (--belt-v2-take-side, --belt-v2-put-side) a hand's take off the lane the game takes from, its put onto the one the game puts on
	void set_hsw_take_side(bool on);
	// (--belt-v2-take-part) a hand that has room for a part of a stack leaves the rest on the belt
	void set_hsw_take_part(bool on);
	void set_hsw_put_side(bool on);
	// (--belt-v2-ef-no-cap) skip capture_from on ef-only flush jobs in worker_loop
	void set_ef_no_cap(bool on) { ef_no_cap_.store(on, std::memory_order_release); }
	bool get_ef_no_cap() const { return ef_no_cap_.load(std::memory_order_acquire); }
	// (--belt-v2-ef-handback-seed) seed front_seen[key].tick on -2 FLOW handback (ticks > 0)
	void set_ef_handback_seed(bool on) { ef_handback_seed_.store(on, std::memory_order_release); }
	bool get_ef_handback_seed() const { return ef_handback_seed_.load(std::memory_order_acquire); }
	// (--belt-v2-ef-hold-obs) pending ef schedule_async batches not yet finished by the worker
	int ef_pending() const { return ef_pending_.load(std::memory_order_acquire); }
	bool has_ef_pending() const { return ef_pending_.load(std::memory_order_acquire) > 0; }
	// (round 14, --belt-v2-worker-priority=low|normal) the worker thread's OS priority from its next job (Windows:
	// THREAD_PRIORITY_LOWEST -2 / NORMAL 0; elsewhere nothing)
	void set_worker_priority(int p) { worker_prio_.store(p); }
	std::atomic<int> worker_prio_{0};
	// (v2-worker-cost, testing) the worker sampled into a file (native_sampler.h)
	void set_sampler(const String &path);
	void sampler_start();
	std::string sampler_path_;
	std::unique_ptr<belt_sampler::Sampler> sampler_;
	// (v2-worker-cost, testing) --belt-v2-hash-log=<file>: a line a job (index, kind, until, the engine's tick and
	// canon_hash, an FNV of its observe results, the drawing's tables_hash() after its capture or 0) for parity runs
	void set_hash_log(const String &path);
	FILE *hash_log_ = nullptr;
	// (hash log) one line from the caller's thread: a tag, a tick and two hashes (a sync update's results, a capture's)
	void hash_note(char tag, int64_t tick, uint64_t a, uint64_t b) {
		if (hash_log_) {
			std::fprintf(hash_log_, "%c %lld %llx %llx%c", tag, (long long)tick, (unsigned long long)a, (unsigned long long)b, 10);
		}
	}
	int64_t hash_jobs_ = 0;
	// (v2-bus-frozen, --belt-v2-capture-coalesce) a plain job with more plain jobs queued behind it skips the drawing's
	// capture when the next one's capture still reaches back to the tables' tick within this many ticks (0 = off: every
	// job captured, as before). On the bus a capture costs as much as the observing (about 40 ms each on the laptop), so
	// with every job captured the worker fell behind the game for good and the drawing stood at the engine's newest tick.
	void set_capture_coalesce(int ticks) { cap_coalesce_.store(ticks < 0 ? 0 : ticks); }
	int get_capture_coalesce() const { return cap_coalesce_.load(); }
	std::atomic<int> cap_coalesce_{ 24 };
	int64_t caps_skipped_ = 0; // (q_mx_) captures left to a later job
	bool take_rule(int64_t tick, int64_t piece);
	bool take_hand(int64_t tick, int64_t piece, int64_t piece2, int kind, int count, int within = 0);
	bool front_gone(int64_t tick, int64_t piece, const PackedInt64Array &uids);
	// data: [uid, piece_key, pos in piece] an item: the game's items on the line after the step
	bool front_present(int64_t tick, int64_t piece, const PackedInt64Array &data);
	bool rebuild(int64_t tick, int64_t piece, const PackedInt64Array &items);
	void step_to(int64_t tick);
	// Steps `ticks` ticks and returns the microseconds the engine spent (no GDScript in between).
	double step_timed(int ticks);
	bool rewind(int k);

	// [uid, piece_key, pos in piece, line, block index] an item, lines in id order, front first
	PackedInt64Array items() const;
	// [uid, line place, block index] an item, front first
	PackedInt64Array line_items(int line) const;
	// [place, count, extent] a block, front first
	PackedInt64Array blocks(int line) const;
	int line_count() const;
	int line_of(int64_t piece) const;
	// (round 13, --belt-v2-lines-native) the lines of the pieces whose (x, y) is within `r` of (sx, sy) (r < 0: all),
	// sorted, each once: belt_v2_adapter.gd lines_drawn() in one call
	PackedInt64Array lines_in(const PackedInt64Array &keys, const PackedFloat32Array &xs, const PackedFloat32Array &ys,
			double sx, double sy, double r) const;
	PackedInt64Array lines_in_router(Object *router_obj, double sx, double sy, double r) const;
	// [speed, length, end, next_line, pieces, count, awake, sink_free (END_SINK: lets items go)]
	PackedInt64Array line_info(int line) const;
	PackedInt64Array line_pieces(int line) const;
	PackedInt32Array order() const;
	// [count, in_put, in_hand, in_rebuild, out_take, out_hand, out_front, out_rebuild, in_cross, out_cross, in_join,
	//  out_join, in_back, out_back]
	PackedInt64Array ledger(int line) const;
	bool ledger_ok() const;
	bool check_blocks() const;
	PackedInt64Array invariant_counts() const;
	int64_t state_hash() const;
	Dictionary stats() const;

	// M2 (art-src/alt/runs/belt-next/M2-PLAN.md sections 2 and 5.2): junction records, fates, holds, relabels.
	// set_junctions: records back to back, [1, unit, side, in0 key, in1 key, out0 key, out1 key, in_prio (-1, 0, 1),
	// out_prio, filter item id, mode (lines_v2::SideMode)] a splitter side, [2, side key, main key, n, limit, mode] a
	// side-load; replaces the last, kept across build() / rebuild_keep() (a side with the same unit, side and pieces
	// keeps its bits, fates and holds).
	void set_junctions(const PackedInt64Array &flat);
	// [jn (sides for END_SPLIT, joins for END_SIDE, -1), input half, low certainty until, made on tick]
	PackedInt64Array line_junction(int line) const;
	int side_index(int64_t unit, int side) const;
	int join_index(int64_t side_key) const;
	int side_count() const;
	int join_count() const;
	// [unit, side, in_line0, in_line1, out_line0, out_line1, in_prio, out_prio, filter, mode, out_turn, last_in, taught,
	//  crossings, fates applied, holds applied, last fate tick, fates kept, holds kept]
	PackedInt64Array side_info(int side) const;
	// [side key, main key, side line, main line, n, limit, mode, joins, fates applied, holds applied, contested,
	//  fates kept, holds kept]
	PackedInt64Array join_info(int join) const;
	// Fate (lines_v2::Fate): out -1 any; not_before 0 none; at -1 none; expire 0 default. False: refused (window).
	bool add_fate(int idx, bool is_join, int64_t uid, int out, int64_t not_before, int64_t at, int64_t expire);
	// until < 0: open.
	bool add_hold(int side, int half, int64_t from, int64_t until);
	bool end_hold(int side, int half, int64_t until, bool all = false, bool cancel_finite = false);
	bool add_join_hold(int join, int64_t from, int64_t until);
	bool end_join_hold(int join, int64_t until);
	void set_side_config(int side, int in_prio, int out_prio, int filter, int mode);
	void set_side_bits(int side, int out_turn, int last_in, bool taught);
	void note_front_read(int side, int half, int64_t front);
	int64_t side_packed_front(int side, int half) const;
	bool relabel(int64_t from, int64_t to);
	int find_uid(int64_t uid) const;
	static void set_outprio_simple(bool on);
	// The welcome's `sfq` (quality names by level), for splitter filters with a quality rule.
	static void set_quality_names(const PackedStringArray &names);
	void note_qualities(const Dictionary &m);
	// An item's quality as noted (its place in the names), -1 when none (tests).
	int quality_of(int64_t uid) const;
	// EV_SHIFT / EV_PIECE_SET through the rewind window; piece_set's items [uid, kind, stack, pos in piece] each.
	bool shift(int64_t tick, int64_t piece, int pos, int amount);
	bool piece_set(int64_t tick, int64_t piece, const PackedInt64Array &items);

	// The v1-wire adapter (lines_v2_wire.h; belt_v2_adapter.gd), M1:
	// observations [type, piece, tick, ...] (lines_v2::ObsType) compared at their ticks, then stepped to `until`;
	// returns [type, piece, tick, outcome (lines_v2::Outcome), events written] an observation, by tick.
	PackedInt64Array observe(const PackedInt64Array &obs, int64_t until);
	// {observed, same, port, shift, whole, stale, unknown, differ, events, rewinds}
	Dictionary wire_stats() const;
	// Every item as build()'s items: [piece_key, pos, uid, kind, stack].
	PackedInt64Array snapshot() const;
	// Made again over `pieces` (build()'s layout) at `tick`: items on `fresh_pieces` from `fresh` (build()'s items),
	// the rest kept as they are. Returns the lines.
	int rebuild_keep(const PackedInt64Array &pieces, const PackedInt64Array &fresh, const PackedInt64Array &fresh_pieces,
			int64_t tick);
	// (M2 step 6, Engine::patch) The lane table changed where `pieces` (6 ints each as build()'s: pieces added or told
	// again) and `removed` (keys) say; `fresh` / `fresh_pieces` as rebuild_keep's. The drawing's tables are brought up to
	// the engine's tick first (its capture), then only the lines those pieces touch are made again. Returns 0 patched, 1 the
	// whole engine made again (the drawing then needs attaching again), -1 nothing to do.
	int patch(const PackedInt64Array &pieces, const PackedInt64Array &removed, const PackedInt64Array &fresh,
			const PackedInt64Array &fresh_pieces, int64_t tick);
	// {patches, made, kept, freed, fallbacks, steals, sets}
	Dictionary patch_stats() const;
	static void set_patch(bool on);
	// Every line with pieces as one number, by front piece key (tests: patch() against build()).
	int64_t canon_hash() const;
	// A piece's items front first: [uid, kind, stack, pos in piece].
	PackedInt64Array piece_items(int64_t piece) const;
	// Ticks the rewind window holds now.
	int held() const;
	// Diagnostics: observe() classifies (SAME or WHOLE) and writes nothing; the engine runs free from its snapshots.
	void set_compare_only(bool on);
	static void set_ring_seam(bool on);
	static void set_tier_join(bool on);
	static void set_fill_loaders(bool on);
	static void set_skip_empty(bool on); // (--belt-v2-skip-empty) Engine::skip_empty
	static void set_scoped_relabel(bool on); // (--belt-v2-scoped-relabel) Engine::scoped_relabel
	static void set_group_uids(int mode); // (v2-worker-cost, --belt-v2-group-uids=on|off|verify) Engine::group_uids 1|0|2
	static void set_scoped_junctions(bool on); // (--belt-v2-scoped-junctions) Engine::scoped_junctions
	static void set_scoped_events(bool on); // (--belt-v2-scoped-events) Engine::scoped_events
	static void set_sched_order(bool on); // (--belt-v2-sched-order) Engine::sched_order
	static void set_take_after_walk(bool on); // (--belt-v2-take-order) Engine::take_after_walk
	static void set_scoped_order(bool on); // (--belt-v2-scoped-order) Engine::scoped_order
	static void set_uid_absent(int mode); // (--belt-v2-uid-absent) Engine::uid_absent_mode
	static void set_check_invariants(int mode); // (--belt-v2-check-invariants=off|count|assert)
	static int get_check_invariants();
	void set_ledger_check(bool on) { ledger_check_.store(on, std::memory_order_release); }
	bool get_ledger_check() const { return ledger_check_.load(std::memory_order_acquire); }
	static void set_strict_owner(bool on); // (--belt-v2-strict-owner=on|off)
	static bool get_strict_owner();
	static void set_patch_prune(bool on); // (--belt-v2-patch-prune=on|off)
	static bool get_patch_prune();
	static void set_hold_mismatch(bool on); // (--belt-v2-hold-mismatch=on|off)
	static bool get_hold_mismatch();
	static void set_return_preflight(bool on); // (--belt-v2-return-preflight=on|off)
	static bool get_return_preflight();
	static void set_drain_loaders(bool on);
	static void set_sink_wall_hold(bool on);
	static bool get_sink_wall_hold();
	static void set_sink_ext_hold(bool on);
	static bool get_sink_ext_hold();
	static void set_drain_tier(bool on);
	static void set_join_speed(bool on);
	static void set_tier_join_free(bool on);
	static void set_side_back(bool on);
	static void set_side_step(bool on);
	static void set_hold_front(bool on);
	static void set_hold_end_all(bool on);
	static void set_hold_since(bool on);
	static void set_hold_keep_pos(int pos);
	static void set_hold_keep_any(bool on);
	static void set_gone_all(bool on);
	static void set_gone_backdate(bool on);
	static void set_hold_trickle(bool on);
	static void set_in_prio_game(bool on);
	static void set_fate_past_hold(bool on);
	static void set_fate_past_gone_only(bool on);
	static void set_fate_past_one(bool on);
	static void set_must_room(bool on);
	static void set_hold_keep_ticks(int n);
	void set_sink_quiet(int ticks);
	void set_shift_tail(bool on);
	void set_sink_stand(bool on);
	void set_sink_first(bool on);
	void set_sink_first_held(bool on);
	void set_stand_hold(bool on);
	void set_stand_early(bool on);
	void set_quiet_redo(bool on);
	void set_quiet_after(int ticks);
	int64_t place_at(int64_t line, int64_t uid, int64_t tick);
	void set_shift_run(bool on);
	void set_ring_shift(int mode);
	// (M2 bus round) WireStats::bus_fix bits (lines_v2_wire.h BUS_*), from the adapter's switches
	void set_bus_fix(int mask);
	void set_sink_start_free(bool on);
	void set_sink_guess_backdate(bool on);
	void set_sink_guess_new(bool on);
	bool get_sink_guess_new() const;
	void set_sink_hold_rebuild(bool on); // (--belt-v2-sink-hold-rebuild) WireStats::sink_hold_rebuild
	void set_sink_trace(const String &path);
	void set_packed_quiet(int n);
	void set_row_mid(int n);
	int get_row_mid() const;
	void set_row_since_max(int n);
	void set_asks_each_job(bool on);
	bool get_asks_each_job() const { return asks_each_job_; }
	int get_row_since_max() const;
	int get_packed_quiet() const;
	void set_shift_quiet(int n);
	int get_shift_quiet() const;
	void set_wall_quiet(int n);
	int get_wall_quiet() const;
	void set_shift_no_overlap(bool on);
	bool get_shift_no_overlap() const;
	void set_whole_carry_guard(bool on);
	bool get_whole_carry_guard() const;
	void set_sink_shift_cap(bool on);
	bool get_sink_shift_cap() const;
	void set_sink_shift_rehold(bool on);
	bool get_sink_shift_rehold() const;
	void set_sink_mid_free(bool on);
	bool get_sink_mid_free() const;
	void set_row_flow_bp(bool on);
	bool get_row_flow_bp() const;
	void set_cross_piece_ask(bool on);
	bool get_cross_piece_ask() const;
	void set_rw_coalesce(bool on);
	bool get_rw_coalesce() const;
	void set_pc_escalate(bool on);
	bool get_pc_escalate() const;
	void set_temp_ttl(int ticks);
	int get_temp_ttl() const;
	void set_hidden_gap(bool on);
	bool get_hidden_gap() const;
	static void set_hidden_gap_ok(bool on);
	static bool get_hidden_gap_ok();
	void set_ew_budget(bool on);
	bool get_ew_budget() const;
	void set_creep_budget(bool on);
	void set_edge_names(bool on);
	void set_cross_kept(bool on);
	void set_cross_date(bool on);
	void set_drawn_tick(int64_t tick);
	bool get_creep_budget() const;
	void set_packed_no_dup(bool on);
	bool get_packed_no_dup() const;
	void set_same_line_keep(bool on);
	bool get_same_line_keep() const;
	void set_ring_wrap(bool on);
	bool get_ring_wrap() const;
	PackedInt64Array take_check_same();
	void set_put_backdate(bool on);
	void set_new_backdate(int ticks);
	void set_new_backdate_any(bool any);
	void set_new_backdate_batch(bool on);
	// (--belt-v2-put-backdate) the drills' drop spots: [lane key, pos] pairs, replacing the last
	void set_put_spots(const PackedInt64Array &flat);
	void set_shift_keep(bool on);
	void set_rewrite_log_on(bool on);
	bool get_rewrite_log_on() const;
	PackedInt64Array take_rewrites();

	// ---- M2, track B (PROGRESS.md#belt-v2-m2-b): splitter junctions on the wire. Their own block so a merge is clean.
	// (integration) the engine's set_junctions (above) also gives the wire its table, [unit, side, in0, in1, out0, out1] a side
	// in the engine's side order: the wire uses it for hints (`sx`), rows, `sh` and the reads of splitter pieces. No splitter
	// record turns the evidence off (nothing but M1's reads). observe() then also takes OBS_HINT / OBS_ROW / OBS_HELD records.
	void set_relabel(bool on);
	void set_whole_preserve(bool on);
	bool get_whole_preserve() const;
	void set_sink_inherit(bool on);
	bool get_sink_inherit() const;
	void set_hints(bool on);
	void set_sink_quiet_out(int ticks);
	void set_hold_max(int ticks);
	void set_evidence_mask(int mask);
	void set_absent_by_place(bool on);
	// Lane keys the wire wants read again (a second send-back of one item), cleared.
	PackedInt64Array take_wire_asks();
	// Interleaved [key, level, ...] wire verification asks, cleared.
	PackedInt64Array take_wire_asks_leveled();
	// Deterministic splitter prediction switches & diagnostics.
	void set_det_split(bool on);
	bool get_det_split() const;
	void set_split_state_recon(bool on);
	void set_split_backpressure(bool on);
	void set_split_equiv(bool on);
	void set_split_adaptive_verify(bool on);
	void set_split_local_correct(bool on);
	void set_split_diag(bool on);
	void set_fullread_ask_suppress(bool on);
	Array splitter_diag_all() const;
	Array splitter_diag_unit(int64_t unit) const;
	int64_t split_diag_snap_size() const;
	// Every call the wire made into the engine's junction rules (tests): [kind, side, half, uid, uid2, a, b, out, accepted] x n
	void set_calls_log(bool on);
	PackedInt64Array take_calls_log();
	bool engine_has_junctions() const;

	// Async (--belt-v2-async): one update's parts (Dictionaries with sl, gr, ew, pc, pu) observed on the worker as
	// observe() would (records of pieces the engine has), then stepped to `until`; returns at once.
	void observe_wire_async(const Array &parts, int64_t until);
	// (--belt-v2-route=native) belt_v2_adapter.gd _for_v1 for an update that changed no v2 lane: each part without the
	// records of the pieces the engine has (lm, ew, sh, pc, pu, dl by their first number; sl, gr by their lane key),
	// the part itself when it has none. Reads only the piece table (the main thread's: build() alone changes it).
	Array parts_for_v1(const Array &parts, Object *router_obj = nullptr, bool inject_demote = false) const;
	bool collect_parts(const Array &parts, Object *router_obj, bool hints_on, bool fresh_reads_all);
	bool obs_empty() const { return collect_obs_.empty(); }
	PackedInt64Array observe_collected(int64_t until, bool counted);
	void prepare_demote(Object *router_obj, int64_t k);
	Array run_v2_sync(Object *router_obj, int64_t k, bool jn, bool outprio_observed, bool snap_tick,
			int patch_mode, int load_reask, int64_t debug_key);
	Array run_patch_async(Object *router_obj, int64_t k, bool jn, bool outprio_observed, bool snap_tick,
			int load_reask);
	PackedInt64Array take_sync_results_into(Object *router_obj);
	PackedInt64Array sched_parts(const Array &parts, int64_t k, Object *router_obj, bool sched_async_on,
			bool put_backdate, bool drill_unread_only, bool drill_fix_place, bool drill_spot_learn,
			bool sched_log_on);
	Dictionary sched_spots_snapshot() const;
	void set_spots_dirty() { spots_dirty_ = true; }
	Array take_sched_log();
	// The finished jobs' observe() results, in order, cleared.
	PackedInt64Array take_results();
	// Worker-tallied observation counts + ledger_breaks + differing [key, tick] pairs, cleared.
	PackedInt64Array take_counts();
	// Queued HRUN decompression [gid, tick] pairs from failed verify_hrun(), cleared.
	PackedInt64Array take_gre_asks();
	Dictionary hrun_stats() const;
	bool verify_hrun(const PackedInt64Array &keys, int64_t tick, int state_stack, int kind, int64_t total_n,
			int64_t front_uid, int front_pos, int back_pos);
	bool has_group(int64_t gid) const;
	PackedInt64Array group_keys(int64_t gid) const;
	bool group_v2_all(int64_t gid, Object *router_obj = nullptr) const;
	// Batched inserter hand prediction (`hsw` stride 11 records) for V2 lines.
	void set_inserter(int64_t unit, int64_t px, int64_t py, int64_t dx, int64_t dy, int64_t belt_stack = 1);
	void set_inserter_stack(int64_t unit, int64_t belt_stack);
	void drop_inserter(int64_t unit);
	void note_ie_hsw(int64_t unit, int64_t tick, bool gone = false);
	int64_t hsw_batch(const PackedInt64Array &records, Object *router_obj = nullptr, bool deltas = false, bool async_on = false);
	Dictionary hsw_stats() const;
	void set_lockfree_status(bool on) { lockfree_status_ = on; }
	void set_debug_key(int64_t key) { debug_key_.store(key, std::memory_order_release); }
	int64_t ledger_breaks_nowait() const { return ledger_breaks_a_.load(std::memory_order_acquire); }
	// Whether a job is queued or running (never waits).
	bool busy() const;
	bool idle() const;
	// Waits for every queued job.
	void wait();
	// The engine's tick, or while a job runs the tick the last finished job left it at (never waits).
	int64_t tick_done() const;
	// {pending, jobs, job_us, waits, wait_us, ledger_breaks}
	Dictionary async_stats() const;
	// (--belt-v2-async) jobs wait in a list until kick() (the client kicks after its frame's drawing, so the worker's
	// capture never meets the next frame's); any other call kicks them first.
	void set_defer(bool on);
	void kick();
	// A BeltLinesDrawNative attached to this engine, brought up to the engine's tick on the worker after each job
	// (its own capture() then has nothing to do); null: none.
	void set_capture(Object *draw);
	// A drawing being freed: waits for every queued/running job, then forgets it as the capture target.
	void detach_capture(uint64_t draw_id);
};

} // namespace godot
