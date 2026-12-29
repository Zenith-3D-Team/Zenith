#pragma once
// BeltLinesDrawNative: the Lines engine's (v2, lines_v2.h) items made drawable (REDESIGN 2.7, PROGRESS.md#belt-v2-draw).
// Reads a BeltLinesNative's engine, never changes it. GPL-3.0 like the rest of Zenith.
//
// Two tables, both plain copies of the engine:
//   items   per item, a short history of (from tick, draw block, offset): written when the item appears, leaves,
//           or changes block, never while its block just moves;
//   blocks  per draw block, keyframes (tick, place, move a tick) written only when the block's motion changes:
//           a full line flowing or standing writes nothing.
// An item's line place at tick t = its block's place at t + its offset. capture() brings both tables to the
// engine's tick, every tick in between read from the engine's undo ring (so a burst of steps, or a rewind
// and replay, is drawn tick for tick). frame() places every item of the lines drawn at ONE drawn clock (a
// float tick): exact at whole ticks, a straight blend in between (a hand-over between lines blends in the
// world), and writes ItemCards' MultiMesh buffers (STRIDE 16, the `belt_base = -2` path: the instance is
// where the item is, the shaders pick its LOD band where it is drawn). belt_lines_v2.gdshaderinc is the GPU
// twin of the same evaluation (gpu_tables()).

#include "belt_lines_native.h"
#include "belt_native_common.h"

#include <atomic>
#include <condition_variable>
#include <thread>

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/image_texture.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/classes/texture2d_array.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector4.hpp>

#include <climits>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace beltlive {
struct Net;
struct Spot;
} // namespace beltlive

namespace godot {

class BeltLinesDrawNative : public RefCounted {
	GDCLASS(BeltLinesDrawNative, RefCounted)

public:
	static constexpr int STRIDE = 16;              // ItemCards.STRIDE
	static constexpr int64_t VARIANT_STEP = 1 << 20; // ItemCards.VARIANT_STEP
	static constexpr int64_t BAND_STEP = int64_t(1) << 28; // ItemCards.BAND_STEP
	static constexpr int MAX_PILE = 8;
	static constexpr int CURVE_PTS = 17;           // a curve's drawn path: points the same share of its lane apart
	static constexpr float SHOW_CLOCK = -1.0e20f;  // BeltMvNative.SHOW_CLOCK
	static constexpr float HIDE_CLOCK = 1.0e20f;   // hides belt_base==-2 in item shaders (f3d_belt_clock < INSTANCE_CUSTOM.w)
	static constexpr float PILE_TURN = 0.45f;      // ItemCards.PILE_TURN
	static constexpr int GPU_KF = 4;               // keyframes a block row holds in gpu_tables()

	struct Entry {
		int64_t from = 0;
		int32_t blk = -1; // -1: not on a line from `from` on
		int32_t off = 0;
		int32_t kind = 0;
		int32_t stack = 1;
	};
	// The shader consumes a four-entry window beginning at the drawn tick.
	// Capture can run several transfers ahead of that tick at a busy splitter.
	// Keep extra intervals on the CPU so a fifth transition cannot erase
	// the only entry covering a frame that has yet to be presented.
	static constexpr int HIST = 4;
	static constexpr int HISTORY_CAP = 12;
	struct Hist {
		Entry e[HISTORY_CAP];
		uint8_t n = 0;
		size_t size() const { return n; }
		bool empty() const { return n == 0; }
		void clear() { n = 0; }
		Entry &back() { return e[n - 1]; }
		const Entry &back() const { return e[n - 1]; }
		Entry &operator[](size_t i) { return e[i]; }
		const Entry &operator[](size_t i) const { return e[i]; }
		void pop_back() { n--; }
		void push_back(const Entry &x) {
			if (n == HISTORY_CAP) {
				erase_front(1);
			}
			e[n++] = x;
		}
		// (--belt-v2-hist-keep) the entry at i goes, the others keep their order
		void erase_at(size_t i) {
			for (size_t k = i + 1; k < n; ++k) {
				e[k - 1] = e[k];
			}
			n--;
		}
		void erase_front(size_t k) {
			for (size_t i = k; i < n; ++i) {
				e[i - k] = e[i];
			}
			n = uint8_t(n - k);
		}
	};
	struct ItemRec {
		uint64_t uid = 0;
		uint64_t prev_uid = 0;
		int64_t uid_from = INT64_MIN;
		uint64_t rec_gen = 0; // monotonic generation assigned only on slot allocation/reuse (preserved across relabel)
		uint64_t mod_seq = 0; // monotonic mutation sequence for lock-free gpu_snap delta detection
		int32_t kind = 0;
		int32_t stack = 1;
		bool live = false;
		uint32_t stamp = 0; // (slow_path's scratch, fast_slow_: on the line at the tick being laid)
		uint32_t resync_seen = 0; // (--belt-v2-resync-prune) stamped in slow_path during resync at R
		// (--belt-v2-draw-back=hold) where frame() last drew it: line, place, drawn clock; the clock its hold began
		int32_t sh_line = -1;
		double sh_place = -1.0;
		double sh_drawn = -1.0e30;
		double sh_hold = -1.0;
		double sh_lag = -1.0; // (--belt-v2-ease) the clock it began trailing the tables ahead of it
		Hist hist;
		// (--belt-v2-draw=gpu) compact slot tracking in gpu_items_ / gpu_kinds_
		int64_t gpu_key = INT64_MIN;
		int32_t gpu_slots[MAX_PILE] = { -1, -1, -1, -1, -1, -1, -1, -1 };
		int32_t gpu_ref_blks[HIST] = { -1, -1, -1, -1 };
		uint32_t gpu_ref_gen[HIST] = { 0, 0, 0, 0 };
		int32_t gpu_synth_slot = -1;
		double gpu_hold_start = -1.0e30;
		int8_t gpu_copies = 0;
		int8_t gpu_band = 0;
		uint8_t gpu_dirty = 0;
		uint8_t gpu_dead_queued = 0;
		uint8_t gpu_leaving_queued = 0;
		int32_t gpu_line0 = -1;
		int32_t idx_line = -1;
		int32_t idx_line_pos = -1;
		int32_t idx_multi_pos = -1;
	};
	struct KF {
		int64_t t = 0;
		int32_t p = 0;
		int32_t v = 0; // the move a tick after t (negative: towards the line's front)
	};
	struct DBlock {
		bool live = false;
		uint64_t blk_gen = 0; // monotonic generation assigned on block slot allocation/reuse
		uint64_t mod_seq = 0; // monotonic mutation sequence for lock-free gpu_snap delta detection
		int32_t line = -1;
		int32_t line_pos = -1;
		int64_t born = 0;
		int32_t mark = -1; // (slow_path's scratch)
		int32_t oldi = -1; // (slow_path's scratch, fast_slow_: its index in the line's old segments)
		uint32_t kept = 0; // (slow_path's scratch, fast_slow_: kept at this stamp)
		int64_t dead = -1;
		int64_t seen = -1;
		bool moving = false;
		std::vector<KF> kf;
		// (--belt-v2-draw=gpu) compact slot, refcount, dirty/keyframe-window & smooth tracking in gpu_blocks_
		int32_t gpu_slot = -1;
		int32_t gpu_ref_cnt = 0;
		uint32_t gpu_gen = 0;
		uint8_t gpu_dirty = 0;
		uint8_t gpu_dead_queued = 0;
		uint8_t gpu_long = 0;
		uint8_t gpu_smooth_queued = 0;
		int64_t gpu_packed_t = INT64_MIN;
		int64_t gpu_smooth_until = INT64_MIN;
		double gpu_hold_start = -1.0e30;
	};
	// A run of an engine block's items in one draw block. An engine block holds one or more: a join keeps both
	// draw blocks (nothing written: the items behind a join were drawn moving apart until then), merged into the
	// bigger once the drawn clock has passed the join (consolidate(): the smaller's items written once).
	struct Seg {
		int32_t count = 0;
		int32_t blk = -1;
		int32_t lead_off = 0; // its first item's offset in its draw block
		int32_t delta = 0;    // its draw block's place - the group's first draw block's place
		int64_t since = 0;    // the tick it moves with the group's first one
	};
	struct Group { // one engine block
		int32_t count = 0;
		std::vector<Seg> segs;
	};
	struct Mirror {
		bool valid = false;
		int32_t ehead = 0;
		int32_t esize = 0;
		std::vector<Group> groups;
		// (fast_slow_) the items at the line's last slow path, front first, and their records: a hint for the next
		std::vector<uint64_t> uids;
		std::vector<int32_t> recs;
	};
	struct Geo {
		bool has = false;
		bool hidden = false;
		int n = 2;
		int32_t meta_len = -1;
		float x[CURVE_PTS] = {};
		float z[CURVE_PTS] = {};
		float x0 = 0.0f, x1 = 0.0f, z0 = 0.0f, z1 = 0.0f; // (rebuild_geo) its points' bounds
	};
	struct KindInfo {
		int variants = 0;
		float lift = 0.0f;
		float pile = 0.07f;
		bool turns = true;
	};
	struct GpuSlotOwner {
		int32_t rec = -1;
		int8_t copy = 0;
	};
	struct GpuKind {
		int base = 0;
		int cap = 0;
		int top = 0;
		int used = 0;
		std::vector<GpuSlotOwner> owners;
		std::vector<int> free_slots;
		int sent_base = -1;
		int sent_top = -1;
		int sent_cap = -1;
		int shrink_frames = 0;
		bool meta_dirty = false;
		PackedFloat32Array mv_buf[2];
		uint8_t mv_buf_presented = 0;
		uint32_t mv_buf_gen[2] = { 0, 0 };
		uint32_t mv_layout_gen = 1;
		std::vector<int32_t> mv_prev_written_slots;
		std::vector<int32_t> slot_lines;
		std::unordered_map<int32_t, int32_t> line_counts;
		int mv_n = 0;
		int mv_cap = 0;
		int mv_sent_n = -1;
		uint64_t mv_hash = 0;
		bool mv_hash_ok = false;
		bool mv_active = false;
		AABB mv_bounds;
		AABB mv_bounds_sent;
		AABB bounds;
		AABB sent_bounds;
		bool bounds_valid = false;
		bool bounds_dirty = true;

		// (--belt-v2-gpu-fastpath) Step 7 per-slot stationary/moving cache & layout index
		struct MvSlotState {
			uint8_t state = 0; // 0 = dirty, 1 = static hidden, 2 = static shown, 3 = moving
			uint8_t dirty_queued = 0;
			int32_t blk0 = -1;
			uint32_t blk_mv_ver = 0;
			int64_t valid_until_t0 = INT64_MIN;
			int32_t moving_pos = -1;
		};
		std::vector<MvSlotState> mv_states;
		std::vector<float> mv_mats; // gk.cap * 16 floats
		std::vector<float> mv_pos;  // gk.cap * 3 floats (aabb x, y, z)
		std::vector<int32_t> mv_out_idx; // slot -> output instance index in mv_buf (-1 if hidden/free)
		// (--belt-v2-gpu-mv-uid) UID-stable MultiMesh output instance index pool.
		std::vector<int32_t> mv_oi_to_slot;    // oi -> local slot s (-1 if tombstone/free)
		std::vector<uint8_t> mv_oi_state;      // 0=unused, 1=live(published), 2=pending_free(tombstone), 3=ready_free, 4=new(this frame)
		std::vector<int32_t> mv_free_oi_ready; // reusable oi indices (already hidden >= 1 published frame)
		std::vector<int32_t> mv_free_oi_pend;  // oi indices released since last published MV frame
		std::vector<int32_t> mv_new_oi_pend;   // oi indices newly allocated since last published MV frame
		int32_t mv_oi_top = 0;                 // high-water mark == mv_n when gpu_mv_uid is on
		bool mv_uid_active = false;
		PackedFloat32Array mv_prev_buf;        // UID-aligned prev_buf populated only on layout changes
		bool mv_prev_is_custom = false;
		bool mv_last_chg = false;
		std::vector<int32_t> mv_moving_slots;
		std::vector<int32_t> mv_dirty_slots;
		bool mv_full_recheck = true;
		bool mv_layout_dirty = true;
		int64_t mv_next_wake_t0 = INT64_MAX;
		int64_t mv_prev_t0 = INT64_MIN;
		double mv_prev_clk_rel = -1.0e30;
		bool mv_static_has = false;
		Vector3 mv_static_lo;
		Vector3 mv_static_hi;
		int64_t mv_key = INT64_MIN;
		std::unordered_map<int32_t, uint32_t> mv_blk_refs;
		bool mv_blk_dirty = false;
		bool mv_static_bounds_dirty = false;
	};
	struct LineBounds {
		bool has = false;
		float x0 = 0.0f, x1 = 0.0f, z0 = 0.0f, z1 = 0.0f;
	};
	struct GpuEvalOut {
		bool valid = false;
		bool hidden = false;
		bool is_copy = false;
		int32_t line = -1;
		float place = -1.0f;
		float x = 0.0f;
		float base_y = 0.0f;
		float y = 0.0f;
		float z = 0.0f;
		float turn = 0.0f;
		float jitter = 0.0f;
		int copy_k = 0;
	};
	struct KeyBuf {
		PackedFloat32Array buf;
		int n = 0;
		int cap = 0;
		int sent_n = -1;
		AABB bounds;
		Vector3 lo, hi;
		uint64_t hash = 0; // (round 18, --belt-v2-skip-same) the buffer's content as last sent
		bool hash_ok = false;
		AABB bounds_sent;
	};
	// One line's state at the end of a tick, from the undo ring (capture's backward sweep).
	// (v2-worker-cost) a Snap's blocks: a run of the capture's block pool (sweep_pool_), pointed at once the sweep is done
	struct BSpan {
		const lines_v2::Block *p = nullptr;
		size_t n = 0;
		size_t size() const { return n; }
		const lines_v2::Block &operator[](size_t i) const { return p[i]; }
	};
	struct Snap {
		int32_t li = -1;
		uint32_t b_off = 0;
		BSpan blocks;
		int32_t head = 0;
		int32_t size = 0;
		const lines_v2::Item *src = nullptr; // the item list as it stood then (absolute indices)
		int32_t src_n = 0;
		bool rebuilt = false; // the item list was laid again during the tick
		bool gap_old = false; // a join rewrote an inner gap of items that were there before the tick
	};
	// (--belt-v2-draw-snap) Immutable triple-buffered evaluation snapshot published at the end of capture_impl():
	// frame() evaluates purely from published_snap_ + published_geo_ + view_cfg_ without ever acquiring tables_mx_.
	struct SnapItem {
		uint64_t uid = 0;
		uint64_t prev_uid = 0;
		int64_t uid_from = INT64_MIN;
		uint64_t uid_at(int64_t t0) const { return t0 < uid_from ? prev_uid : uid; }
		uint64_t rec_gen = 0;
		uint64_t mod_seq = 0;
		int32_t rec_idx = 0;
		int32_t kind = 0;
		int32_t stack = 1;
		uint32_t hist_off = 0;
		uint8_t hist_n = 0;
	};
	struct SnapBlock {
		uint64_t blk_gen = 0;
		uint64_t mod_seq = 0;
		int32_t line = -1;
		uint32_t kf_off = 0;
		uint32_t kf_n = 0;
	};
	struct SnapPiece {
		int32_t piece_id = -1;
		int32_t off = 0;
		int32_t len = 1;
	};
	struct TopoLine {
		int32_t speed = 0;
		int32_t length = 0;
		uint32_t p_off = 0;
		uint32_t p_n = 0;
	};
	struct SnapLine {
		int32_t packed_front = -1;
		int64_t packed_since = 0;
		uint32_t r_off = 0;
		uint32_t r_n = 0;
	};
	struct TopoSnap {
		std::vector<TopoLine> lines;
		std::vector<SnapPiece> pieces;
		std::vector<int32_t> ghost_slot;
		uint64_t struct_key = 0;
		uint64_t topo_gen = 0;
		int64_t geo_epoch = -1;
		int64_t patch_seq = 0;
		int32_t ghost_base = INT32_MAX; // (--belt-v2-gone-ghost) lines from here on: gone pieces' old lines (always drawn)
		std::shared_ptr<const beltlive::Net> net; // (--belt-playback=live) else none
	};
	struct EvalSnap {
		std::vector<SnapItem> items;
		std::vector<Entry> entries; // flattened Hist entries referenced by SnapItem::hist_off / hist_n
		std::vector<SnapBlock> blocks;
		std::vector<KF> kfs;
		std::vector<SnapLine> lines;
		std::vector<int32_t> lr; // indices into `items`
		std::vector<uint64_t> line_mod_gen;
		std::shared_ptr<const TopoSnap> topo;
		int32_t max_rec_idx = 0;
		uint64_t epoch = 0;
		uint64_t gen = 0;
		int64_t cap_tick = INT64_MIN;
		uint64_t struct_key() const { return topo ? topo->struct_key : 0; }
		int64_t geo_epoch() const { return topo ? topo->geo_epoch : -1; }
		int64_t patch_seq() const { return topo ? topo->patch_seq : 0; }
		int32_t ghost_base() const { return topo ? topo->ghost_base : INT32_MAX; }
		uint64_t topo_gen() const { return topo ? topo->topo_gen : 0; }
	};
	struct GeoSnap {
		std::vector<Geo> geo;
		int64_t geo_gen = 0;
		int64_t geo_epoch = -1;
	};
	struct SmoothState {
		uint64_t gen = 0;
		int32_t sh_line = -1;
		double sh_place = -1.0;
		double sh_drawn = -1.0e30;
		double sh_hold = -1.0;
		double sh_lag = -1.0;
	};
	enum SmoothMode { SMOOTH_STRICT = 0, SMOOTH_LEGACY = 1, SMOOTH_OFF = 2 };
	struct FrameCfg {
		bool view_on = false;
		float view[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
		uint64_t view_clear_gen = 0;
		bool draw_sq_on = false;
		float draw_sq[3] = { 0.0f, 0.0f, -1.0f };
		bool seam_hold_on = true;
		bool seam_outer_sq_on = false;
		float seam_outer_sq[3] = { 0.0f, 0.0f, -1.0f };
		uint64_t seam_ready_gen = 0;
		std::shared_ptr<const std::vector<uint64_t>> seam_ready_chunks;
		float height = 0.0f;
		bool frame_lean = true;
		bool back_hold = true;
		int smooth_mode = SMOOTH_STRICT;
		double back_cap = 16.0;
		double back_hold_ticks = 6.0;
		double back_glide = 2.0;
		double back_slack = 0.0;
		bool ease_on = true;
		double ease_ticks = 30.0;
		double ease_snap = 384.0;
		bool skip_same = false;
		int32_t chunk = 1024;
		bool threads = true;
		std::shared_ptr<const std::unordered_map<int32_t, KindInfo>> kinds;
		uint64_t kinds_gen = 0;
		bool lod_split = false;
		Vector3 lod_anchor;
		double lod_d1 = 36.0;
		double lod_d2 = 72.0;
		Vector2 lod_jit;
		uint64_t lod_thresh_gen = 0;
	};

private:
	Ref<BeltLinesNative> engine_;
	const lines_v2::Engine *eng_ = nullptr;
	std::atomic<int64_t> cap_tick_{ INT64_MIN }; // tables hold the engine up to this tick
	std::atomic<int64_t> tables_from_{ INT64_MIN }; // (v2-bus-holes) the first tick the tables hold since they were last laid whole (INT64_MIN: none)
	// (v2-worker-cost) capture_impl's backward sweep's buffers, kept between captures (no allocation a capture)
	struct SweepCur {
		uint32_t stamp = 0;
		std::vector<lines_v2::Block> blocks;
		int32_t head = 0, size = 0;
		const lines_v2::Item *src = nullptr;
		int32_t src_n = 0;
	};
	std::vector<SweepCur> sweep_cur_;
	uint32_t sweep_cur_stamp_ = 0;
	std::vector<std::vector<Snap>> sweep_per_;
	std::vector<lines_v2::Block> sweep_pool_;
	std::vector<uint8_t> sweep_iflags_;
	std::vector<int32_t> sweep_pre_size_;
public:
	// (v2-worker-cost, testing) FNV of the tables' content (live records' ids, kinds, stacks and histories; live blocks'
	// lines, ticks and keyframes; the captured tick), for parity runs; the caller holds the tables or is their capturer.
	uint64_t tables_hash() const;
	int64_t tables_hash_v() { std::lock_guard<std::mutex> lk(tables_mx_); return int64_t(tables_hash()); }
private:
	int64_t st_worker_caps_ = 0;    // captures the engine's worker made (BeltLinesNative::set_capture)
	int64_t st_skipped_ = 0;
	bool frame_skip_ = false;
	std::thread hold_thr_;
	int64_t st_frame_skips_ = 0, st_skip_run_ = 0, st_skip_run_max_ = 0;
	mutable Array last_truth_;
	mutable std::mutex pos_uid_mx_;
	mutable uint64_t pos_uid_epoch_ = ~0ull;
	mutable uint64_t pos_uid_gen_ = ~0ull;
	mutable std::unordered_map<uint64_t, int32_t> pos_uid_map_;
	// (--belt-v2-async) The tables' lock: the engine's worker holds it while it captures; frame() and the other reads
	// take it, so they wait only for a capture, never for the worker's observing (frame() reads only the engine's
	// lines and pieces, which only build() changes, on the main thread). async_skip_: capture() on the main thread
	// skips while the worker runs (the worker captures when its update is in) instead of waiting for it.
	mutable std::mutex tables_mx_;
	// (round 18, --belt-v2-defer-setters) The main thread's setters (set_pieces, update_pieces, set_height,
	// set_curve_blend, set_kind) never wait for the tables' lock: while a frame (its pool chunks starved on a small PC) or
	// the engine's worker (a lane-changing update holds it throughout) has it they are queued and applied, in order, by the
	// next holder of the lock (apply_pending_locked, called with it held).
	struct Pend {
		int type = 0;
		std::vector<int64_t> meta;
		int a = 0, b = 0, c = 1;
		double x = 0.0, y = 0.0, z = 0.0;
		double d1 = 0.0, d2 = 0.0;
		float jx = 0.0f, jy = 0.0f;
	};
	std::mutex pend_mx_;
	std::vector<Pend> pend_;
	std::atomic<int> pend_n_{ 0 };
	bool defer_setters_ = false;
	bool skip_same_ = false;
	int64_t st_same_ = 0, st_sent_ = 0;
	std::atomic<int64_t> st_deferred_{ 0 };
	void apply_op(const Pend &op);
	void submit(Pend &&op);
	bool async_skip_ = false;
	bool capture_skip_ = true; // (--belt-v2-capture-skip) try_lock on main-thread capture() and no-op early exit
	// (--belt-v2-capture-yield, on; off = round 5) A capture on the engine's worker lets a waiting frame() in at a tick
	// boundary (the tables then complete to that tick, past the drawn clock + YIELD_AHEAD; consolidate() skipped while
	// the capture is unfinished), so a frame waits for at most one tick's capture, not the whole one. Resyncs (a
	// rewind, a rebuild) hold the lock throughout.
	bool yield_on_ = true;
	// (--belt-v2-yield-resync, on; off = round 6) also yields in a resync after a rewind (not a rebuild: the tables are
	// empty then) once the resync's tick is past the drawn clock + YIELD_AHEAD (what the frame draws is older than
	// anything the resync truncates or writes), between lines of its re-lay and at each tick of the sweep and the
	// forward pass; and in the backward sweep of every capture (it reads only the engine).
	bool yield_resync_ = true;
	int64_t st_yields_resync_ = 0;
	int64_t st_resync_from_ = -1; // (stats() last_resync_from) the tick the last resync after a rewind re-laid from
	// (--belt-v2-resync=touched, on; all = round 7) after a rewind only the lines an event changed in the engine's past
	// (Engine::marks_since) and the lines joined to them (next / feeders, both ways) are truncated and laid again; every
	// other line replayed exactly as the tables hold it (the engine is deterministic) and keeps its records. A rewind
	// whose replay changed nothing re-lays nothing.
	bool resync_touched_ = true;
	int64_t st_resync_lines_ = 0, st_resync_none_ = 0, st_resync_part_ = 0;
	std::vector<int64_t> s_dirty_;
	int64_t mark_seq_ = 0; // (Engine::mark_seq) the engine's marks this drawing has taken
	std::vector<uint8_t> s_relay_;      // per line: laid again in this capture's resync (partial)
	std::vector<int32_t> s_kept_moving_; // (partial resync) clean lines' moving blocks, back in moving_ past the old tick
	static constexpr int64_t YIELD_AHEAD = 3;
	std::atomic<bool> frame_wants_{ false };
	std::atomic<int64_t> frame_t0_{ INT64_MAX };
	bool mid_capture_ = false;
	std::atomic<bool> cap_resync_{ false }; // (a capture resyncing: a frame's wait for it counted apart)
	int64_t st_yields_ = 0, st_resync_waits_ = 0;
	int capture_impl(std::unique_lock<std::mutex> *lk = nullptr);
	void wait_engine() const {
		if (engine_.is_valid()) {
			engine_->wait();
		}
	}
	// Without async_skip_ (tests, tools) every read sees the engine as it is after the queued updates.
	void tables_wait() const {
		if (!async_skip_) {
			wait_engine();
		}
	}
	// (--belt-v2-capture=old: off) a line laid again finds its items' records from the last time it was (not a hash
	// lookup each), its items gone by a walk beside the new list (not a hash set of it), its old draw blocks by index
	// (not a search each): the same tables, a capture after corrections about half the time
	bool fast_slow_ = true;
	uint32_t stamp_ = 0;
	int64_t st_sweep_us_ = 0, st_quick_us_ = 0, st_quickfail_us_ = 0, st_slow_us_ = 0, st_end_us_ = 0;
	int64_t seen_ticks_ = -1;      // engine stats.ticks at the last capture (a build resets it)
	int64_t seen_rewound_ = 0;
	size_t seen_lines_ = 0;
	int64_t seen_patches_ = 0; // (M2 step 6) Engine::stats.patches at the last capture: lines added by a patch are not a new engine

	std::vector<ItemRec> recs_;
	std::vector<int32_t> rec_free_;
	uint64_t next_rec_gen_ = 1;
	uint64_t next_blk_gen_ = 1;
	uint64_t next_mod_seq_ = 1;
	int64_t live_recs_count_ = 0;
	std::unordered_map<uint64_t, int32_t> by_uid_;
	std::vector<DBlock> blocks_;
	std::vector<int32_t> blk_free_;
	std::vector<std::vector<int32_t>> line_blks_;
	std::vector<int32_t> ghost_line_blks_;
	std::vector<std::vector<int32_t>> line_recs_;
	std::vector<int32_t> cross_line_recs_;
	std::vector<int32_t> tmp_rec_work_;
	std::vector<int32_t> tmp_blk_work_;
	std::vector<uint64_t> line_mod_gen_;
	std::vector<uint64_t> cap_line_gen_;
	bool retired_pending_ = false;
	bool retired_all_pending_ = false;
	std::vector<int32_t> retired_relay_lines_;
	std::vector<uint8_t> retired_line_flag_;
	void mark_retired_line(int32_t li);
	void detach_retired_blocks();
	void bump_line_gen(int32_t li);
	void block_set_line_index(int32_t bi, int32_t line);
	void rec_update_line_index(int32_t ri);
	void rec_remove_line_index(int32_t ri);
	struct SlowOld {
		int32_t blk;
		int32_t first;
		int32_t delta;
		int64_t since;
	};
	struct SlowRun {
		int32_t eb;
		int32_t start;
		int32_t count;
		int32_t blk;
		int32_t P;
	};
	std::vector<SlowOld> slow_old_;
	std::vector<int32_t> slow_recix_;
	std::vector<SlowRun> slow_runs_;
	std::vector<int32_t> slow_kept_;
	std::vector<Group> slow_groups_;
	int64_t live_blocks_count_ = 0;
	bool stats_fast_ = true;
	std::vector<int32_t> moving_;
	std::vector<Mirror> mirrors_;

	std::unordered_map<int64_t, std::vector<int32_t>> metas_; // piece key -> lane meta (9)
	std::vector<Geo> geo_;                                    // by engine piece index
	std::atomic<bool> geo_dirty_{ true };
	// (items-move, --belt-v2-meta-relay) pieces whose meta came by update_pieces after the engine patch that made them
	// (run_v2_sync / run_patch_async hand the patched keys back only after the patch): laid again by refresh_geo
	std::vector<int64_t> geo_keys_;
	std::atomic<bool> geo_keys_pend_{ false };
	bool meta_relay_ = true;
	size_t geo_pieces_ = 0;
	int64_t geo_epoch_seen_ = -1, geo_seq_ = 0; // (M2 step 6) the engine's piece log the geometry is made up to
	Geo geo_of(size_t i) const;
	Geo geo_from_meta(const std::vector<int32_t> &m) const;
	void refresh_geo();
	float height_ = 0.0f;
	double curve_blend_ = 0.75;
	std::unordered_map<int32_t, KindInfo> kinds_;
	std::unordered_map<int64_t, KeyBuf> bufs_;
	// frame()'s chunks of items (CHUNK each), evaluated on the worker pool, each into buffers of its own
	struct Chunk {
		struct Out {
			int64_t key = 0;
			std::vector<float> data;
			int n = 0;
			Vector3 lo, hi;
		};
		std::vector<Out> outs;
		std::vector<int32_t> frees;
		int64_t drawn = 0;
	};
	static constexpr int32_t CHUNK = 16384;
	// (set_chunk, --belt-v2-chunk) item records a chunk: smaller ones spread a frame over the pool's threads (a view
	// of a few thousand items was one chunk, evaluated on the main thread alone)
	int32_t chunk_ = 1024;
	std::vector<Chunk> chunks_;
	bool threads_ = true;
	// (set_view) the ground rect drawn, in tiles (x0, z0, x1, z1); lines outside it skip evaluation. Off: every line.
	bool view_on_ = false;
	float view_[4] = {0.0f, 0.0f, 0.0f, 0.0f};
	int64_t st_culled_ = 0;
	std::vector<uint8_t> drawn_;
	// (--belt-v2-frame-lean, set_frame_lean) frame()'s per-frame overhead cut: the culled line set kept while the lines
	// asked for, the view and the geometry are the same; prune once a drawn tick (t0), consolidate after a capture.
	bool frame_lean_ = true;
	// (--belt-v2-frame-index, round 13) built after each capture that changed the tables (on the capturing thread, under
	// the lock): every record listed by the lines its history touches (CSR), the records whose last entry left every
	// line (dead_, freed by frame() as before), each line's pieces (culling without reading the engine) and the lines
	// with a group of 2+ draw blocks (consolidate's only work). frame() then evaluates the drawn lines' records only, in
	// the same record order (the same buffers, bit for bit), not every record. index_ok_ false: frame() as before.
	bool index_on_ = false;
	bool index_ok_ = false;
	uint64_t index_gen_ = 0, evl_gen_ = ~0ull;
	uint64_t hist_writes_ = 0; // add_entry / rec_of / truncations: the index is stale when this moved
	uint64_t struct_key_ = 0;
	size_t n_lines_ = 0;
	std::vector<int32_t> lr_off_, lr_, dead_, lp_off_, lp_, cons_lines_, evl_;
	std::vector<uint8_t> cons_line_flag_;
	std::vector<uint8_t> evm_;
	bool evl_use_ = false;
	int64_t st_index_us_ = 0, st_index_n_ = 0, st_evl_n_ = 0;
	void build_index();
	void prune_all();
	int64_t pruned_t0_ = INT64_MIN; // (frame_index) the last frame's t0, every record's history pruned to it
	void index_after(uint64_t hw0, int64_t cap0, int64_t rs0, size_t blocks0);
	void consolidate_line(size_t li, int64_t from);
	// (--belt-v2-draw-back=hold, round 9) a correction that puts a drawn item behind where it was drawn (same line, at
	// most back_cap_) holds it where it was till the line catches it up; held over back_hold_ticks_ (60), it slides back
	// at back_glide_ (2/256 tile) a tick. Off (round 8): drawn where the tables say, a step back.
	bool back_hold_ = true;
	int smooth_mode_ = SMOOTH_STRICT;
	double back_cap_ = 16.0;
	double back_hold_ticks_ = 6.0; // held this long before sliding back
	double back_glide_ = 2.0;       // 1/256 tile a tick, sliding back
	double back_slack_ = 0.0;       // never drawn more than this ahead of the tables: the rest slides back at once
	std::atomic<int64_t> st_back_held_{0};
	int pipe_depth_ = 1;
	bool pipe_depth_explicit_ = false;
	mutable bool view_q_valid_ = false;
	mutable float view_q_[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
	mutable bool snap_view_q_valid_ = false;
	mutable float snap_view_q_[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
	uint64_t snap_view_clear_gen_ = 0;
	uint64_t cpu_view_clear_gen_ = 0;
	static bool update_view_hyst(const float raw[4], bool &has_prev, float q[4]);
	mutable std::mutex pend_attach_mx_;
	Ref<BeltLinesNative> pend_attach_eng_;
	std::atomic<bool> pend_attach_has_{ false };
	void finish_pending_attach_locked();
	// (--belt-v2-ease=on, M2 plan 2.8 / P6) the other way: a correction that puts a drawn item AHEAD of where it was drawn
	// (same line) is caught up at no more than twice its line's step a tick (a whole block is eased as one: its items
	// share the shift); trailing for more than ease_ticks_ (30) ticks, or by more than ease_snap_ (1.5 tile), it snaps
	// (counted). Off: M1's jump. The backward half is back_hold_ above.
	bool ease_on_ = true;
	double ease_ticks_ = 30.0;
	double ease_snap_ = 384.0;
	std::atomic<int64_t> st_eased_{0}, st_ease_snaps_{0};
	int64_t st_relabels_ = 0;
	// (M2 integration) the engine's relabels already swapped here, by tick: a resync that lays a tick again meets the same
	// relabels in the undo ring and must not swap them back (a relabel is a swap: twice is none); pruned behind the window
	struct DoneRelabel {
		uint64_t a = 0;
		uint64_t b = 0;
		int32_t la = -1;
		int32_t lb = -1;
	};
	std::unordered_map<int64_t, std::vector<DoneRelabel>> rl_done_;
	// (--belt-v2-relabel-resync, on) undo relabels after R when capture truncates past them, so slow_path(R) sees pre-relabel UIDs.
	bool relabel_resync_ = false;
	int64_t st_relabel_undone_ = 0;
	// (--belt-v2-sweep=first|old) the backward sweep takes a line saved twice in a tick from its first save
	bool sweep_first_ = true;
	// (--belt-v2-hist-keep=on|off) a full history (HISTORY_CAP entries) that gets another loses its second-oldest, not its oldest,
	// while the oldest still covers a clock the drawing can ask for (the item was drawn nowhere before its first entry)
	bool hist_keep_ = true;
	// (--belt-v2-dead-line=hold) an entry on a line the engine no longer has (a restitch took it) is passed over for the next entry
	static inline bool dead_hold_s_ = true;
	int64_t st_hist_merged_ = 0;
	uint32_t sweep_stamp_ = 0;
	std::vector<uint32_t> sweep_seen_;
	int64_t st_sweep_dup_ = 0;
	int64_t lean_cons_t0_ = INT64_MIN; // (frame_lean) the drawn tick draw blocks were last merged at
	uint64_t drawn_key_ = 0;
	bool drawn_key_ok_ = false;
	int64_t lean_pruned_t0_ = INT64_MIN;
	int64_t geo_gen_ = 0;

	// (--belt-v2-resync-prune) prune zombie records left on surviving DBlocks after resync at R
	bool resync_prune_ = true;
	uint32_t resync_stamp_ = 0;
	uint32_t resync_cur_stamp_ = 0;
	uint64_t st_resync_zombies_ = 0;

	// (v2-build-flicker, --belt-v2-patch-rehome, on) Engine::patch() remakes the lines a belt change touches (ids reused,
	// pieces' offsets new) and empties its undo ring, so the drawing's records before the patch, kept as (line, place) of
	// the old lines, were placed on the new lines: a frame drawing a tick before the patch (the drawn clock lags the
	// tables) showed one side of a mined or placed belt nowhere, or packed onto the new belt, until the clock reached it.
	// The lines' layout (piece keys and offsets) is kept from the last capture; after a patch every item's entries
	// before the re-lay tick on a changed line are moved, tick for tick, onto copies of their blocks on the new line that
	// now holds the same piece (a shift of the offset), or none where the piece is gone. off = before.
	bool patch_rehome_ = true;
	// (v2-rebuild-frame, --belt-v2-rehome-partial, on) the re-home above also on a partial resync (--belt-v2-resync=touched
	// after a rewind: the lines an event changed laid again from R). In the client every update's reads rewind the
	// engine, so every capture is partial and the re-home never ran there (patch_rehome_skips = every patch; only Belt
	// Lab's synchronous engine took the full path): after a belt was mined or placed the frames still drawing ticks
	// before it placed a whole line's records (old places) on its new layout, the loop drawn over other items for the
	// drawn clock's lag (~17 frames). off = before (full resyncs only).
	bool rehome_partial_ = true;
	// (v2-rebuild-frame, --belt-v2-draw-jump, 0.5) A frame between two ticks blends an item's place along its line, or,
	// on another line (a hand-over, a ring's seam), its two world points: one tick long. Where the item's two ticks are
	// far apart in the world (a relabel or re-lay moving its id by whole places, as after a belt is built or mined, when
	// the bridge's re-read names the line's items again on one tick) the blend drew every such item in between: the whole
	// line out of place for the one frame drawing that tick. Points over this many tiles apart are not blended: the
	// frame draws the nearer tick's. 0 (`=lerp`) = before. Shader twin: f3d_v2_jump (belt_lines_v2.gdshaderinc).
	// (one for every drawing: a process-wide switch, read by the static snapshot evaluator too)
	static inline std::atomic<float> draw_jump_{ 0.5f };
	// (--belt-v2-jump-hold=on|off, default on) When jump_far() triggers between t0 and t0+1, hold t0's point
	// across the entire fractional tick [t0, t0+1) instead of snapping early to t0+1 at frac >= 0.5. Matches
	// birth (e0 < 0 -> hidden until t0+1) and death (e1 < 0 -> held until t0+1) so OUT_SHIFT/OUT_WHOLE
	// replacements never carve 1-frame holes at frac >= 0.5. Shader twin: sign of f3d_v2_jump (< 0 = hold).
	static inline std::atomic<bool> draw_jump_hold_{ true };
	static inline bool jump_far(float ax, float az, float bx, float bz) {
		const float j = draw_jump_.load(std::memory_order_relaxed);
		const float dx = bx - ax, dz = bz - az;
		return j > 0.0f && dx * dx + dz * dz > j * j;
	}
	// (--belt-blend-limit=on|off, default on) How far apart (1/256 tile) an item's places at two ticks may be on the same
	// line and still be blended for the frames between them. The two are always one tick apart (floor(clock) and the
	// next), whatever the clock's rate. Forward (the place gets smaller), belt motion explains the line's speed, and a
	// correction up to BLEND_EASED on top is caught up smoothly (eff_ease_snap_val); but under a slot (BLEND_SLOT), the
	// step of two alike items changing places on a standing lane, unless the line itself is that fast. Backward no belt
	// moves: a correction only, BLEND_BACK. Never over BLEND_FAR, the limit for every line before (off; and a line so
	// fast), and still where a place becomes a way through the world (a ring's seam, whose places wrap: the line's
	// limit, whichever way).
	// A longer step is records of alike items changing places: every one of them stands at the first tick's place till
	// the next tick (as --belt-v2-jump-hold), so the lane is a whole tick's picture in every frame.
	// The snapshot drawing hands the forward limit to the shader in f3d_v2_lines (w: 0 = not drawn, else this limit;
	// 1 = drawn, written by a library from before the switch: the shader takes BLEND_FAR).
	static constexpr int32_t BLEND_FAR = 128;
	static constexpr int32_t BLEND_EASED = 32;
	static constexpr int32_t BLEND_MARGIN = 8;
	static constexpr int32_t BLEND_SLOT = 63; // (a slot is 64)
	static constexpr int32_t BLEND_BACK = BLEND_EASED + BLEND_MARGIN;
	static inline std::atomic<bool> blend_limit_{ true };
	static inline int32_t blend_limit_for(int32_t speed) {
		if (!blend_limit_.load(std::memory_order_relaxed)) {
			return BLEND_FAR;
		}
		return std::min(BLEND_FAR, std::max(speed + BLEND_MARGIN, std::min(BLEND_SLOT, speed + BLEND_EASED)));
	}
	// Whether an item's step along its line, from one tick's place to the next's, is blended; limit: blend_limit_for().
	static inline bool step_blends(double from, double to, int32_t limit) {
		return to > from ? to - from <= double(limit < BLEND_FAR ? std::min(limit, BLEND_BACK) : limit) : from - to <= double(limit);
	}
	// Two world points of the same line's ticks more than BLEND_FAR apart along it: a ring's seam is a tick's way.
	static inline bool same_line_jump_far(float ax, float az, float bx, float bz, int32_t limit) {
		const float dx = bx - ax, dz = bz - az, m = float(limit) / 256.0f;
		return (limit < BLEND_FAR && dx * dx + dz * dz > m * m) || jump_far(ax, az, bx, bz);
	}
	struct LayP {
		int64_t key = 0;
		int32_t off = 0;
		int32_t len = 0;
		int32_t pi = -1; // (--belt-v2-gone-ghost) its piece index then: its geometry in lay_geo_
	};
	std::vector<std::vector<LayP>> lay_;
	std::vector<int32_t> lay_speed_;
	bool lay_ok_ = false;
	// (v2-underground-relay, --belt-v2-gone-ghost, on) A patch that takes pieces away (a belt mined, belts replaced by an
	// underground pair) is captured at the engine's tick, the drawn clock ~15-20 ticks behind it, and the game's items on
	// those pieces are there until the change's tick. The re-home put the records' entries before it on no block (the
	// piece is gone from the new table), so they vanished that much early (24 items at station R's underground toggle,
	// 18 frames). Now such an entry goes onto a ghost line: a copy of its old line with the old geometry (the GeoSnap
	// published with that layout, lay_geo_), its block dead at the re-lay's tick; ghost lines live in the snapshot after
	// the engine's lines (EvalSnap::ghost_base on; DBlock::line GHOST_LINE + slot) until the drawn clock is past them.
	// Snapshot draws only (--belt-v2-gpu-snap, the default); off = before (not drawn).
	bool gone_ghost_ = true;
	// (v2-underground-relay, --belt-v2-turn-ghost, on) A belt turned with R keeps its unit, so its piece key: the re-home
	// found the piece in the new table and moved the records' earlier entries onto it, drawn on its new (turned)
	// geometry for the drawn clock's lag before the game turned it (the owner's "turning the belt"). A piece whose
	// geometry changed is now treated as gone for those entries (onto the ghost of its old line, old geometry), and a
	// line whose pieces kept keys, offsets and lengths but not geometry counts as changed. off = before.
	bool turn_ghost_ = true;
	int64_t st_turn_pieces_ = 0;
	bool geo_moved(int32_t old_pi, int32_t new_pi) const;
	static constexpr int32_t GHOST_LINE = 1 << 28;
	struct GhostLine {
		bool live = false;
		int64_t dead = 0;
		int32_t speed = 0;
		int32_t length = 0;
		std::vector<SnapPiece> pieces; // piece_id: index in geos
		std::vector<Geo> geos;
	};
	std::vector<GhostLine> ghosts_;
	std::vector<int32_t> ghost_slot_; // (publish_snap_locked's scratch) ghost slot -> its line in the snapshot, -1 none
	std::shared_ptr<const GeoSnap> lay_geo_;
	int64_t lay_seq_ = -1, lay_epoch_ = -2;
	int64_t st_ghost_lines_ = 0, st_ghost_blocks_ = 0;
	void lay_geo_check_locked();
	void ghosts_prune_locked(int64_t t0);
	static constexpr int64_t REHOME_BACK = 120; // ticks before the re-lay re-homed (the drawn clock lags less)
	int64_t st_rehome_ = 0, st_rehome_items_ = 0, st_rehome_ghosts_ = 0, st_rehome_gone_ = 0, st_rehome_skip_ = 0;
	void save_layout();
	void rehome_after_patch(int64_t c);

	// stats
	int64_t st_records_ = 0, st_kf_ = 0, st_blocks_ = 0, st_slow_ = 0, st_cheap_ = 0, st_resync_ = 0,
			st_rewinds_ = 0, st_lost_ = 0, st_capture_us_ = 0, st_eval_us_ = 0, st_drawn_ = 0;
	int64_t st_ticks_ = 0;
	// frame(): frames, the slowest, those over 1 ms, and its waits for the worker's capture (the tables' lock)
	int64_t st_ph_prep_ = 0, st_ph_eval_ = 0, st_ph_join_ = 0, st_ph_cons_ = 0, st_ph_cons_n_ = 0; // (stats) frame()'s phases, microseconds
	int64_t st_frames_ = 0, st_frame_max_us_ = 0, st_frames_over1_ = 0, st_lock_waits_ = 0, st_lock_wait_us_ = 0,
			st_lock_wait_max_ = 0;
	int64_t st_why_[16] = {}; // (why a tick's change took the slow path: cheap_path's checks in order)

	// (--belt-v2-draw-snap, --belt-v2-gpu-snap, --belt-v2-gpu-smooth) lock-free immutable draw snapshot state
	std::atomic<bool> draw_snap_{ false };
	std::atomic<bool> gpu_snap_{ true };
	std::atomic<bool> gpu_smooth_exact_{ true };
	mutable std::mutex snap_mx_;
	std::shared_ptr<EvalSnap> snap_pool_[4];
	std::shared_ptr<const EvalSnap> published_snap_;
	std::shared_ptr<TopoSnap> topo_pool_[3];
	std::shared_ptr<const TopoSnap> published_topo_;
	std::shared_ptr<GeoSnap> geo_pool_[3];
	std::shared_ptr<const GeoSnap> published_geo_;
	uint64_t snap_epoch_ = 1;
	uint64_t snap_gen_ = 0;
	uint64_t topo_gen_ = 1;
	uint64_t published_topo_gen_ = 0;
	int64_t snap_pruned_t0_ = INT64_MIN;
	int64_t published_geo_gen_ = -1;
	int64_t published_snap_geo_epoch_ = -1;
	int64_t published_snap_piece_seq_ = -1;
	bool published_snap_ready_ = false;
	std::vector<int32_t> snap_counts_;
	std::vector<int32_t> snap_tmp_ls_;
	std::vector<uint32_t> snap_tmp_ln_;
	std::vector<uint32_t> snap_tmp_seen_;
	uint32_t snap_tmp_stamp_ = 1;
	std::atomic<int64_t> st_snap_publishes_{ 0 };
	std::atomic<int64_t> st_snap_us_{ 0 };
	mutable std::atomic<int64_t> st_gpu_truth_skips_{ 0 };
	bool is_gpu_mode() const { return gpu_mode_.load(std::memory_order_acquire); }
	bool snap_cpu_on() const { return draw_snap_.load(std::memory_order_acquire) && !gpu_mode_.load(std::memory_order_acquire); }
	bool snap_gpu_on() const {
		return draw_snap_.load(std::memory_order_acquire) && gpu_mode_.load(std::memory_order_acquire) &&
				gpu_snap_.load(std::memory_order_acquire) && gpu_smooth_exact_.load(std::memory_order_acquire);
	}
	bool snap_on() const {
		return draw_snap_.load(std::memory_order_acquire) &&
				(!gpu_mode_.load(std::memory_order_acquire) ||
						(gpu_snap_.load(std::memory_order_acquire) && gpu_smooth_exact_.load(std::memory_order_acquire)));
	}
	bool gpu_legacy_on() const { return gpu_mode_.load(std::memory_order_acquire) && !snap_on(); }

	// Leaf mutex for cheap frame() config setters (view, height, kinds, smoothing flags)
	mutable std::mutex view_mx_;
	FrameCfg view_cfg_;
	std::unordered_map<int32_t, KindInfo> view_kinds_mut_;

	// Leaf mutex protecting frame-side stats read by stats()/reset_stats()
	mutable std::mutex frame_stats_mx_;
	// Protects frame-owned gpu_* tables (gpu_items_, gpu_blocks_, gpu_kinds_, gpu_rec_st_, gpu_blk_st_)
	// against concurrent access from WorkerThreadPool gpu_stage_frame() and main-thread setters/queries.
	// Lock order: tables_mx_ (if held) -> gpu_frame_mx_ -> leaf mutexes (snap_mx_, view_mx_, frame_stats_mx_).
	mutable std::mutex gpu_frame_mx_;

	// Frame-private state for draw_snap_ (only touched by frame_snap(), attach(), clear())
	std::vector<SmoothState> smooth_;
	std::vector<SmoothState> smooth_prev_;
	uint64_t smooth_epoch_ = 0;
	std::vector<uint8_t> snap_drawn_;
	uint64_t snap_drawn_key_ = 0;
	bool snap_drawn_key_ok_ = false;
	uint64_t snap_drawn_valid_epoch_ = 0;
	bool lines_seq_guard_ = true;
	uint64_t snap_evl_gen_ = ~0ull;
	std::vector<int32_t> snap_evl_;
	std::vector<uint8_t> snap_evm_;

	void snap_prune_locked(int64_t t0);
	std::shared_ptr<GeoSnap> build_geo_snap_locked();
	void publish_geo_locked();
	void publish_snap_locked(int64_t snap_tick);
	void clear_snap_locked();
	bool update_snap_drawn(const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, const PackedInt64Array &lines, int64_t ggen, int64_t &culled_delta);
	void sync_view_to_tables_locked();
	void sync_tables_to_view_locked();
	Array frame_snap(const PackedInt64Array &lines, double drawn);
	// (--belt-v2-playback, belt_lines_draw_playback.cpp) recorded readings drawn instead of v2's items; frame-owned
	struct Playback;
	std::shared_ptr<Playback> pb_;
	std::atomic<int64_t> metas_gen_{ 0 }; // raised whenever metas_ or the curves' blend change
	bool playback_covers(double drawn) const;
	void playback_geo();
	bool playback_point(int32_t lane, double place, float &x, float &z) const;
	void playback_put(int64_t uid, int32_t kind, int32_t stack, const KindInfo &ki, const Vector3 &pos);
	Array playback_upload();
	Array frame_playback(const FrameCfg &cfg, double drawn);
	// One item's instances, as eval_chunk_snap lays them, at the end of `out`; the bounds of `n` such grown.
	static void put_item(int64_t uid, int64_t var, int32_t stack, const KindInfo &ki, const Vector3 &pos, std::vector<float> &out, int &n, Vector3 &lo, Vector3 &hi);
	// (--belt-playback=live, belt_lines_draw_live.cpp) the bridge's readings beside v2's items, in frame_snap(). Set
	// before the first frame (under the tables' lock); its contents are the frame's.
	struct LiveDraw;
	std::shared_ptr<LiveDraw> live_;
	std::shared_ptr<const beltlive::Net> build_live_net_locked();
	void live_begin(const EvalSnap &snap, double drawn, size_t chunks, int64_t t_start);
	bool live_take(int c, const EvalSnap &snap, const GeoSnap *gsnap, float height, const SnapItem &it, int32_t kind, int32_t stack, double drawn, int32_t line, double place, Vector3 &pos, bool &hidden);
	void live_settle();
	static bool live_point(const GeoSnap *gsnap, const beltlive::Net &net, const beltlive::Spot &s, float height, Vector3 &pos, bool &hidden);
	void live_end(const GeoSnap *gsnap, const FrameCfg &cfg, size_t c);
	void live_done();
	Array truth_points_from_bufs(const PackedFloat32Array &rects) const;
	static const Entry *entry_at_hist(const Hist &h, int64_t t);
	static const Entry *skip_dead_snap(const Hist &h, const Entry *e, const EvalSnap &snap);
	static const Entry *entry_at_snap_item(const EvalSnap &snap, const SnapItem &it, int64_t t);
	static const Entry *skip_dead_snap_item(const EvalSnap &snap, const SnapItem &it, const Entry *e);
	const Entry *skip_dead(const Hist &h, const Entry *e) const;
	static int32_t place_at_snap(const EvalSnap &snap, const SnapBlock &b, int64_t t);
	static int32_t piece_at_snap(const EvalSnap &snap, const SnapLine &L, int32_t d);
	static int32_t piece_at_topo(const TopoSnap &topo, const TopoLine &L, int32_t d);
	static void point_snap(const EvalSnap &snap, const GeoSnap *gsnap, int32_t line, double place, float &x, float &z, bool &hidden);
	static int32_t snap_blend_limit(const EvalSnap &snap, int32_t line);
	static bool eval_item_snap(const EvalSnap &snap, const GeoSnap *gsnap, float height, const SnapItem &it, double drawn, Vector3 &pos, int32_t &line, double &place, bool &hidden);
	static bool eval_item_place_snap(const EvalSnap &snap, const SnapItem &it, double drawn, int32_t &line, double &place, const Entry *&out_e0, const Entry *&out_e1, int32_t &out_p0, int32_t &out_p1);
	bool hold_back_step(SmoothState &sm, const EvalSnap &snap, const FrameCfg &cfg, double drawn, int32_t line, double &place, bool place_valid = true);
	void hold_back_snap(SmoothState &sm, const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, double drawn, int32_t line, double &place, Vector3 &pos, bool &hidden);

	// scratch
	std::vector<lines_v2::Item> s_items_, s_oitems_;
	std::vector<int32_t> s_places_, s_oplaces_;
	std::vector<lines_v2::Block> s_blocks_, s_oblocks_;

	// (--belt-v2-draw=gpu, belt_lines_draw_gpu.cpp) incremental GPU tables & LOD band state
	std::atomic<bool> gpu_mode_{ false };
	std::atomic<bool> gpu_vars_all_{ false };
	std::atomic<bool> gpu_tight_bounds_{ true };
	std::atomic<bool> gpu_compact_tight_{ true };
	std::atomic<bool> gpu_fastpath_{ true };
	int64_t gpu_base_ = INT64_MIN;
	int64_t gpu_last_t0_ = 0;
	double gpu_last_drawn_ = 0.0;
	bool gpu_has_drawn_ = false;
	beltn::Records gpu_items_;
	beltn::Records gpu_blocks_;
	std::unordered_map<int64_t, GpuKind> gpu_kinds_;
	std::vector<int32_t> gpu_dirty_recs_;
	std::vector<int32_t> gpu_dirty_blks_;
	std::vector<int32_t> gpu_dead_recs_;
	std::vector<int32_t> gpu_dead_blks_;
	std::vector<int32_t> gpu_long_blks_;
	int64_t gpu_pruned_t0_ = INT64_MIN;
	int64_t gpu_geo_gen_sent_ = -1;
	int64_t gpu_geo_epoch_sent_ = -1;
	std::vector<uint8_t> gpu_lines_drawn_;
	std::vector<uint8_t> gpu_line_dirty_tmp_;
	int64_t st_snap_force_full_ = 0;
	bool gpu_last_force_full_ = false;
	std::vector<float> gpu_lines_buf_;
	std::vector<float> gpu_geo_buf_;
	int32_t gpu_lines_count_ = 0;
	int32_t gpu_ghost_base_ = INT32_MAX; // (--belt-v2-gone-ghost) the uploaded lines table's first ghost line
	int32_t gpu_pts_start_ = 0;
	AABB gpu_bounds_;
	bool gpu_bounds_valid_ = false;
	std::vector<LineBounds> gpu_line_bounds_;
	bool gpu_lod_split_ = false;
	Vector3 gpu_lod_anchor_;
	Vector3 gpu_lod_anchor_last_;
	double gpu_lod_d1_ = 36.0;
	double gpu_lod_d2_ = 72.0;
	Vector2 gpu_lod_jit_;
	std::atomic<bool> gpu_lod_thresh_dirty_{ false };
	size_t gpu_band_cursor_ = 0;
	size_t gpu_fast_sweep_rem_ = 0;
	size_t gpu_band_clear_rem_ = 0;
	bool gpu_band_saw_nonzero_ = false;
	bool gpu_has_nonzero_band_ = false;

	struct GpuSynthBlk {
		int32_t slot = -1;
		int32_t rec = -1;
		int64_t expire_t0 = 0;
	};
	struct GpuFutureRec {
		int32_t rec = -1;
		int64_t wake_t0 = 0;
	};
	struct GpuSnapPos {
		int32_t line = -1;
		float place = -1.0f;
	};
	struct GpuVoteBin {
		int32_t q = 0;
		int count = 0;
		double sum = 0.0;
	};
	struct GpuNewBlkVote {
		int32_t bi = -1;
		bool next_tick = false;
		int total = 0;
		int shifted = 0;
		std::vector<GpuVoteBin> bins;
	};
	std::vector<int32_t> gpu_blk_free_;
	int32_t gpu_blk_top_ = 0;
	std::vector<int32_t> gpu_deferred_free_blk_slots_;
	std::vector<GpuSynthBlk> gpu_synth_blks_;
	std::vector<int32_t> gpu_smooth_blks_;
	std::vector<GpuFutureRec> gpu_future_recs_;
	std::vector<int32_t> gpu_leaving_recs_;
	// Reusable per-frame scratch buffers for gpu_frame() (zero per-frame heap allocs)
	std::vector<int32_t> gpu_s_blks_;
	std::vector<int32_t> gpu_s_rcs_;
	uint32_t gpu_s_stamp_ = 0;
	std::vector<uint32_t> gpu_s_blk_snap_stamp_;
	std::vector<GpuSnapPos> gpu_s_blk_snap_val_;
	std::vector<uint32_t> gpu_s_rec_snap_stamp_;
	std::vector<GpuSnapPos> gpu_s_rec_snap_val_;
	std::vector<uint32_t> gpu_s_new_blk_stamp_;
	std::vector<uint32_t> gpu_s_vote_stamp_;
	std::vector<int32_t> gpu_s_vote_idx_;
	std::vector<GpuNewBlkVote> gpu_s_votes_;
	std::vector<float> gpu_s_mv_tmp_;
	int64_t gpu_reset_gen_ = 0;
	int64_t st_gpu_items_pages_dirty_ = 0;
	int64_t st_gpu_blocks_pages_dirty_ = 0;
	int64_t st_gpu_active_smooth_blks_ = 0;
	int64_t st_gpu_active_smooth_recs_ = 0;
	int64_t st_gpu_mv_kind_scans_ = 0;
	int64_t st_gpu_mv_slot_evals_ = 0;
	int64_t st_gpu_items_pages_ = 0;
	int64_t st_gpu_items_rows_ = 0;
	int64_t st_gpu_items_top_ = 0;
	int64_t st_gpu_blocks_pages_ = 0;
	int64_t st_gpu_blocks_rows_ = 0;
	int64_t st_gpu_blk_top_ = 0;
	int64_t st_gpu_blk_free_ = 0;
	int64_t st_gpu_relayouts_ = 0;
	int64_t st_gpu_items_free_slots_ = 0;
	float gpu_height_ = 0.0f;

	// (--belt-v2-gpu-snap + --belt-v2-gpu-smooth=exact) frame-owned snapshot GPU state (never touched by worker)
	struct GpuRecSt {
		uint64_t rec_gen = 0;
		uint64_t mod_seq = 0;
		uint64_t uid = 0;
		uint64_t prev_uid = 0;
		int64_t uid_from = INT64_MIN;
		uint64_t uid_at(int64_t t0) const { return t0 < uid_from ? prev_uid : uid; }
		int32_t kind = 0;
		int32_t stack = 1;
		int64_t gpu_key = INT64_MIN;
		int32_t gpu_slots[MAX_PILE] = { -1, -1, -1, -1, -1, -1, -1, -1 };
		int32_t ref_blks[HIST] = { -1, -1, -1, -1 };
		uint64_t ref_blk_gen[HIST] = { 0, 0, 0, 0 };
		int32_t synth_slot = -1;
		int32_t synth_slot2 = -1;
		int8_t copies = 0;
		int8_t band = 0;
		bool band_deferred = false;
		bool in_live = false;
		int32_t live_pos = -1;
		bool smooth_active = false;
		int32_t smooth_pos = -1;
		int32_t bound_blk = -1;
		uint64_t bound_blk_gen = 0;
		int32_t bound_off = 0;
		int32_t gpu_line0 = -1;
		int64_t next_wake_t0 = INT64_MAX;
		bool in_wake = false;
		bool wake_is_hide = false;
		bool sm_saved_hidden = false;
		SmoothState sm;
	};
	struct GpuBlkSt {
		uint64_t blk_gen = 0;
		uint64_t mod_seq = 0;
		int32_t line = -1;
		int32_t gpu_slot = -1;
		int32_t ref_cnt = 0;
		bool in_live = false;
		int32_t live_pos = -1;
		bool smooth_active = false;
		int32_t smooth_pos = -1;
		int64_t kf_wake_t0 = INT64_MAX;
		bool in_wake = false;
		uint32_t was_smooth_stamp = 0;
		uint32_t mv_ver = 1;
		uint32_t mv_bumped_stamp = 0;
		int64_t mv_cache_t0 = INT64_MIN;
		int64_t mv_static_until = INT64_MIN;
		std::vector<int64_t> mv_watch_kinds;
		uint64_t prev_blk_gen = 0;
		int32_t min_smooth_off = INT32_MAX;
		SmoothState sm;
		SmoothState prev_sm;
	};
	struct GpuSnapEvalRec {
		int32_t si = -1;
		int32_t ri = -1;
		int32_t cur_line = -1;
		int32_t cur_b0 = -1;
		int32_t cur_off = 0;
		int32_t cur_b1 = -1;
		size_t first_e = 0;
		double cur_place = -1.0;
		double sm_place = -1.0;
		int32_t p0 = 0;
		int32_t p1 = 0;
		bool e0_eq_e1 = false;
		bool same_line_blend = true;
		bool mat_blend = false;
		bool moved = false;
		SmoothState new_sm;
	};
	struct GpuSmoothBin {
		double blk_place = 0.0;
		double sh_drawn = -1.0e30;
		double sh_hold = -1.0;
		double sh_lag = -1.0;
		int count = 0;
	};
	struct GpuBlkSmoothVote {
		int32_t bi = -1;
		std::vector<GpuSmoothBin> bins;
	};
	uint64_t gpu_snap_epoch_ = 0;
	uint64_t gpu_last_snap_gen_ = 0;
	uint64_t gpu_last_kinds_gen_ = 0;
	uint64_t gpu_last_lod_thresh_gen_ = 0;
	uint64_t gpu_struct_key_sent_ = 0;
	std::shared_ptr<const EvalSnap> gpu_prev_snap_;
	std::vector<uint64_t> gpu_prev_line_mod_gen_;
	uint32_t snap_evm_stamp_ = 0;
	std::vector<uint32_t> snap_evm_stamp_vec_;
	double gpu_prev_drawn_ = 0.0;
	int64_t gpu_prev_t0_ = INT64_MIN;
	bool gpu_prev_has_drawn_ = false;
	std::vector<uint8_t> gpu_prev_drawn_mask_;
	std::vector<GpuRecSt> gpu_rec_st_;
	std::vector<GpuBlkSt> gpu_blk_st_;
	std::vector<int32_t> gpu_live_recs_;
	std::vector<int32_t> gpu_live_blks_;
	std::vector<int32_t> gpu_active_smooth_blks_;
	std::vector<int32_t> gpu_active_smooth_recs_;
	std::vector<int32_t> gpu_wake_blks_;
	std::vector<int32_t> gpu_wake_recs_;
	uint32_t gpu_snap_stamp_ = 0;
	uint32_t gpu_cur_pos_stamp_ = 0;
	uint32_t gpu_prev_pos_stamp_ = 0;
	std::vector<uint32_t> gpu_cur_rec_stamp_;
	std::vector<int32_t> gpu_cur_rec_pos_;
	std::vector<uint32_t> gpu_prev_rec_stamp_;
	std::vector<int32_t> gpu_prev_rec_pos_;
	std::vector<uint32_t> gpu_blk_changed_stamp_;
	std::vector<uint32_t> gpu_blk_skipped_stamp_;
	std::vector<uint32_t> gpu_blk_voted_stamp_;
	std::vector<uint32_t> gpu_blk_vote_idx_stamp_;
	std::vector<int32_t> gpu_blk_vote_idx_;
	std::vector<GpuBlkSmoothVote> gpu_blk_votes_;
	std::vector<uint32_t> gpu_rec_seen_stamp_;
	std::vector<uint32_t> gpu_rec_drawn_dirty_stamp_;
	std::vector<int32_t> gpu_steady_rec_list_;
	std::vector<int32_t> gpu_eval_si_list_;
	std::vector<GpuSnapEvalRec> gpu_eval_tmp_;
	std::vector<int32_t> gpu_woken_blks_tmp_;

	struct GpuMvPrimaryEval {
		bool cls_done = false;
		bool cls_moving = false;
		int32_t cls_blk0 = -1;
		uint32_t cls_blk_ver = 0;
		int64_t cls_valid_until = INT64_MIN;
		bool eval_done = false;
		bool valid = false;
		bool hidden = false;
		float x = 0.0f;
		float y0 = 0.0f;
		float z = 0.0f;
		float turn0 = 0.0f;
		float jitter = 0.0f;
	};
	uint64_t gpu_mv_eval_stamp_ = 0;
	std::vector<uint64_t> gpu_mv_eval_rec_stamp_;
	std::vector<GpuMvPrimaryEval> gpu_mv_eval_rec_;
	uint32_t gpu_mv_bump_stamp_ = 1;
	std::vector<int32_t> gpu_mv_bumped_blks_;
	bool gpu_mv_dirty_all_ = true;
	bool gpu_prev_fastpath_ = true;
	float gpu_mv_prev_height_ = 0.0f;
	float gpu_mv_prev_draw_jump_ = -1.0f;
	int32_t gpu_lines_limit_sent_ = 0; // blend_limit_for(0) the lines table was written with
	int32_t gpu_mv_prev_limit_ = 0;

	const EvalSnap *gpu_active_snap_ = nullptr;
	double gpu_active_drawn_ = 0.0;
	static double eff_back_cap_val(int mode, double raw_cap) {
		return mode == SMOOTH_STRICT ? std::min(raw_cap, 16.0) : (mode == SMOOTH_OFF ? 0.0 : raw_cap);
	}
	static double eff_hold_ticks_val(int mode, double raw_ticks) {
		return mode == SMOOTH_STRICT ? std::min(raw_ticks, 6.0) : (mode == SMOOTH_OFF ? 0.0 : raw_ticks);
	}
	static double eff_ease_snap_val(int mode, double raw_snap) {
		return mode == SMOOTH_STRICT ? std::min(raw_snap, 32.0) : (mode == SMOOTH_OFF ? 0.0 : raw_snap);
	}
	bool snap_has_neighbor_conflict(const EvalSnap &snap, double drawn, int32_t line, double raw_place, double cand_place, bool is_hold,
			double prev_drawn = -1.0e30, const FrameCfg *cfg = nullptr) const;

	void gpu_apply_start_headroom();
	void gpu_sync_fastpath_meta();
	void gpu_mv_invalidate_all(bool reset_oi = true);
	void gpu_mv_uid_reset(GpuKind &gk);
	void gpu_mv_uid_release_slot(GpuKind &gk, int32_t s);
	int32_t gpu_mv_uid_alloc_oi(GpuKind &gk, int32_t s);
	void gpu_mv_uid_promote_and_trim(GpuKind &gk);
	void gpu_mv_uid_build_prev(GpuKind &gk, const float *cur_buf, int cur_n, int cur_cap,
			const PackedFloat32Array &old_front, int prev_n, bool was_active);
	void gpu_mv_clear_kind_buf(GpuKind &gk, bool reset_oi);
	static void gpu_mv_write_tombstone(float *dst);
	void gpu_mv_mark_blk_bumped(int32_t bi);
	void gpu_mv_set_slot_blk_watch(GpuKind &gk, int slot, int32_t new_blk0);
	void gpu_mv_clear_kind_watches(GpuKind &gk);
	void gpu_snap_reset();
	void gpu_snap_add_live_rec(int32_t ri);
	void gpu_snap_rem_live_rec(int32_t ri);
	void gpu_snap_add_live_blk(int32_t bi);
	void gpu_snap_rem_live_blk(int32_t bi);
	void gpu_snap_add_smooth_blk(int32_t bi);
	void gpu_snap_rem_smooth_blk(int32_t bi);
	void gpu_snap_add_smooth_rec(int32_t ri);
	void gpu_snap_rem_smooth_rec(int32_t ri);
	void gpu_snap_set_blk_wake(int32_t bi, int64_t wt);
	void gpu_snap_set_rec_wake(int32_t ri, int64_t wt);
	int32_t gpu_snap_ensure_blk_slot(int32_t bi, const EvalSnap &snap, const FrameCfg &cfg, int64_t t0);
	void gpu_snap_pack_blk_raw(int32_t bi, const EvalSnap &snap, const FrameCfg &cfg, int64_t t0);
	void gpu_snap_write_blk_const(int32_t slot, int32_t line, float t0_f, float place);
	void gpu_snap_free_rec_slots(int32_t ri);
	void gpu_snap_retire_rec(int32_t ri, uint32_t u_stamp);
	void gpu_snap_compact_kind(GpuKind &gk);
	int gpu_snap_target_band(const SnapItem &it, const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, int64_t t0, int cur_band) const;
	int gpu_snap_sweep_bands(const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, int64_t t0);
	void gpu_snap_rebuild_geo_and_lines(const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, bool need_geo, bool need_lines,
			bool fastpath, Ref<Image> &out_geo, Ref<Image> &out_lines, bool &bounds_changed);
	SmoothState gpu_snap_reconstruct_prev_sm(int32_t ri, uint64_t rec_gen, uint32_t u_stamp) const;
	void gpu_snap_commit_rec(const GpuSnapEvalRec &ev, const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, int64_t t0, float t0_f);
	void gpu_mark_all_legacy_dirty_locked();

	struct KindSent {
		bool dressed = false;
		int variants = 0;
		bool turns = true;
	};
	struct GpuKindDelta {
		int64_t key = 0;
		int base = 0;
		int top = 0;
		int cap = 0;
		AABB bounds;
	};
	struct GpuMvDelta {
		int64_t key = 0;
		int n = 0;
		int cap = 0;
		int chg = 0;
		AABB bounds;
		PackedFloat32Array buf;
	};
	// godot-cpp 4.5 Dictionary move assignment overwrites a live reference.
	// Copy just the page handles on frame replacement to release their old
	// images. The frame's vectors can still move without copying buffers.
	struct GpuPageHandles {
		Dictionary items_pages;
		Dictionary blocks_pages;
		GpuPageHandles &operator=(const GpuPageHandles &) = default;
	};
	struct StagedMeta {
		double req_tick = -1.0;
		Vector3 req_square = Vector3(0.0f, 0.0f, -1.0f);
		float height = 0.0f;
		int64_t cap_tick = INT64_MIN;
		uint64_t snap_epoch = 0;
		uint64_t live_seq = 0;
	};
	struct TruthTblDelta {
		bool all_items = false;
		bool all_blocks = false;
		int items_w = 0;
		int items_h = 0;
		int items_layers = 0;
		int blocks_w = 0;
		int blocks_h = 0;
		int blocks_layers = 0;
		std::vector<std::pair<int, std::vector<float>>> items_pages;
		std::vector<std::pair<int, std::vector<float>>> blocks_pages;
		bool has_lines = false;
		std::vector<float> lines;
		bool has_geo = false;
		std::vector<float> geo;
		int64_t base = INT64_MIN;
		int64_t reset_gen = -1;
		std::vector<GpuKindDelta> kinds;
	};
	struct GpuStagedFrame : GpuPageHandles {
		bool valid = false;
		bool skipped = false;
		bool empty = false;
		bool force_clear = false;
		int64_t base = 0;
		double clock_rel = 0.0;
		double height = 0.0;
		int32_t pts_start = 0;
		int32_t line_count = 0;
		Ref<Image> lines_img;
		Ref<Image> geo_img;
		std::vector<GpuKindDelta> kinds;
		AABB bounds;
		bool bounds_changed = false;
		bool tight_bounds = true;
		std::vector<GpuMvDelta> mv_kinds;
		int64_t drawn_items = 0;
		int rebanded = 0;
		int64_t reset_gen = 0;
		std::vector<int64_t> deferred_band_keys;
		StagedMeta meta;
		std::shared_ptr<const EvalSnap> snap;
		std::shared_ptr<const GeoSnap> gsnap;
		std::vector<uint8_t> drawn_mask;
		std::shared_ptr<TruthTblDelta> truth_delta;
	};

	// Cached StringNames (initialized in ctor, portable C++17)
	StringName sn_epoch_;
	StringName sn_dressed_;
	StringName sn_prepare_band_key_;
	StringName sn_variant_count_;
	StringName sn_turns_;
	StringName sn_prepare_;
	StringName sn_lift_;
	StringName sn_pile_step_;
	StringName sn_put_mv_;
	StringName sn_put_records_;
	StringName sn_restore_records_;
	StringName sn_restore_kind_;
	StringName sn_set_bounds_;
	StringName sn_mv_mode_;
	StringName sn_mv_max_band_;
	StringName sn_pages_;
	StringName sn_all_;
	StringName sn_f3d_v2_items_;
	StringName sn_f3d_v2_blocks_;
	StringName sn_f3d_v2_lines_;
	StringName sn_f3d_v2_geo_;
	StringName sn_f3d_v2_params_;

	// Main-thread CPU post state (moved from belt_lines_draw.gd _frame_post)
	std::unordered_map<int64_t, KindSent> cpu_kinds_sent_;
	std::unordered_map<int64_t, int> cpu_shown_;
	std::unordered_map<int64_t, AABB> cpu_aabb_sent_;
	int64_t cpu_upload_frame_ = 0;
	int64_t cpu_cards_epoch_ = -1;

	// Main-thread GPU upload state + staged frame (moved from belt_lines_v2_gpu.gd apply_frame)
	// Lock order: tables_mx_ -> gpu_frame_mx_ -> gpu_staged_mx_ (leaf lock).
	// gpu_apply_staged() MUST NEVER lock tables_mx_ or gpu_frame_mx_.
	struct GpuPendingRequeue {
		bool has_pending = false;
		bool force_clear = false;
		bool items_all = false;
		bool blocks_all = false;
		bool lines_dirty = false;
		bool geo_dirty = false;
		bool kinds_dirty = false;
		bool mv_dirty = false;
		bool truth_full = false;
		std::vector<int> items_pages;
		std::vector<int> blocks_pages;
		std::vector<int64_t> kind_keys;
		void clear() {
			has_pending = false;
			force_clear = false;
			items_all = false;
			blocks_all = false;
			lines_dirty = false;
			geo_dirty = false;
			kinds_dirty = false;
			mv_dirty = false;
			truth_full = false;
			items_pages.clear();
			blocks_pages.clear();
			kind_keys.clear();
		}
	};
	enum GpuAuditMode { GPU_AUDIT_OFF = 0, GPU_AUDIT_SAMPLE = 1, GPU_AUDIT_STRICT = 2 };
	struct GpuUploadShadow {
		bool valid = false;
		int items_w = 0;
		int items_h = 0;
		int items_layers = 0;
		int items_fmt = -1;
		std::vector<std::vector<float>> items_pages;
		int blocks_w = 0;
		int blocks_h = 0;
		int blocks_layers = 0;
		int blocks_fmt = -1;
		std::vector<std::vector<float>> blocks_pages;
		std::vector<float> lines;
		std::vector<float> geo;
		Vector4 params = Vector4(0.0f, 0.0f, 0.0f, 0.0f);
		int64_t base = INT64_MIN;
		int64_t reset_gen = -1;
		std::unordered_map<int64_t, GpuKindDelta> kinds;
		std::unordered_map<int64_t, bool> cards_mmi_visible;
		std::unordered_map<int64_t, int> cards_mmi_vis_count;
		std::unordered_map<int64_t, int> cards_rec_base;
		std::unordered_map<int64_t, int> cards_rec_n;
		std::unordered_map<int64_t, int> cards_rec_cap;
		std::unordered_map<int64_t, bool> cards_mv_active;
		std::unordered_map<int64_t, bool> cards_loading;
		void clear() {
			valid = false;
			items_w = 0;
			items_h = 0;
			items_layers = 0;
			items_fmt = -1;
			items_pages.clear();
			blocks_w = 0;
			blocks_h = 0;
			blocks_layers = 0;
			blocks_fmt = -1;
			blocks_pages.clear();
			lines.clear();
			geo.clear();
			params = Vector4(0.0f, 0.0f, 0.0f, 0.0f);
			base = INT64_MIN;
			reset_gen = -1;
			kinds.clear();
			cards_mmi_visible.clear();
			cards_mmi_vis_count.clear();
			cards_rec_base.clear();
			cards_rec_n.clear();
			cards_rec_cap.clear();
			cards_mv_active.clear();
			cards_loading.clear();
		}
	};
	mutable std::mutex gpu_staged_mx_;
	GpuStagedFrame gpu_staged_[2];
	int gpu_stage_write_idx_ = 0;
	int gpu_stage_read_idx_ = 0;
	int gpu_stage_queued_ = 0;
	mutable std::mutex gpu_presented_mx_;
	StagedMeta gpu_presented_meta_;
	std::shared_ptr<const EvalSnap> gpu_presented_snap_;
	std::shared_ptr<const GeoSnap> gpu_presented_gsnap_;
	std::vector<uint8_t> gpu_presented_drawn_mask_;
	GpuUploadShadow gpu_presented_tbl_;
	bool gpu_pipe_applied_ = false;
	bool gpu_truth_tbl_seeded_ = false;
	int64_t gpu_truth_tbl_reset_gen_ = -1;
	int64_t gpu_truth_tbl_relayouts_ = -1;
	int gpu_truth_tbl_items_pages_ = 0;
	int gpu_truth_tbl_blocks_pages_ = 0;
	GpuPendingRequeue gpu_requeue_;
	bool gpu_force_clear_pending_ = false;
	int gpu_audit_mode_ = GPU_AUDIT_OFF;
	int64_t gpu_audit_frame_ = 0;
	std::atomic<int64_t> st_gpu_upload_refused_{ 0 };
	int64_t st_gpu_requeues_ = 0;
	int64_t st_gpu_audit_runs_ = 0;
	int64_t st_gpu_audit_mismatches_ = 0;
	std::atomic<bool> gpu_shadow_on_{ false };
	std::atomic<bool> gpu_job_cfg_{ true };
	std::atomic<bool> gpu_presented_truth_{ true };
	mutable std::atomic<bool> gpu_presented_truth_armed_{ false };
	std::atomic<uint64_t> gpu_live_seq_{ 0 };
	std::atomic<bool> seam_hold_{ true };
	std::atomic<bool> gpu_mv_fast_{ true };
	std::atomic<bool> gpu_mv_uid_{ true };
	std::atomic<bool> snap_delta_on_{ true };
	std::atomic<bool> gpu_worker_wtp_{ false };
	struct GpuMvSentMeta {
		int n = -1;
		int cap = -1;
		AABB bounds;
		int64_t epoch = -1;
	};
	std::unordered_map<int64_t, GpuMvSentMeta> gpu_up_mv_sent_;
	// Persistent GPU staging worker thread (P0.3)
	mutable std::mutex gpu_worker_mx_;
	std::condition_variable gpu_worker_cv_;
	std::thread gpu_worker_thread_;
	bool gpu_worker_running_ = false;
	bool gpu_worker_stop_req_ = false;
	bool gpu_worker_has_job_ = false;
	bool gpu_worker_busy_ = false;
	PackedInt64Array gpu_worker_lines_;
	double gpu_worker_drawn_ = 0.0;
	bool gpu_worker_mv_on_ = false;
	int gpu_worker_mv_max_band_ = 0;
	Vector3 gpu_worker_req_square_;
	bool gpu_worker_has_cfg_ = false;
	FrameCfg gpu_worker_cfg_;
	void gpu_worker_loop();
	void gpu_worker_ensure_started();
	GpuUploadShadow gpu_shadow_;
	void record_requeue_locked(const GpuStagedFrame &dropped);
	void drain_requeue_locked();
	bool gpu_upload_tex_array_checked(const Dictionary &dict, Ref<Texture2DArray> &tex,
			const StringName &param_name, int64_t &out_bytes, bool is_items);
	void gpu_shadow_update_from_staged(const GpuStagedFrame &st, const Vector4 &params, Object *cards_obj,
			bool items_ok, bool blocks_ok);
	void gpu_presented_tbl_apply_locked(const TruthTblDelta &td, const Vector4 &params);
	static Array gpu_truth_points_from_tbl(const GpuUploadShadow &sh, double req_tick, const PackedFloat32Array &rects);
	Array gpu_truth_points_from_presented_snap(const EvalSnap &snap, const GeoSnap *gsnap,
			const std::vector<uint8_t> &drawn_mask, double req_tick, float height, const PackedFloat32Array &rects) const;
	bool gpu_stage_frame_meta_cfg(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band,
			const Vector3 &req_square, const FrameCfg *job_cfg);
	bool gpu_frame_core_cfg(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band,
			const Vector3 &req_square, const FrameCfg *job_cfg, GpuStagedFrame &out);
	bool gpu_frame_snap_core(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band,
			const Vector3 &req_square, const FrameCfg *job_cfg, GpuStagedFrame &out);
	static GpuEvalOut gpu_eval_slot_from_shadow(const GpuUploadShadow &sh, int abs_slot, float clk_rel,
			bool check_drawn_mask);
	Ref<Texture2DArray> gpu_up_items_tex_;
	Ref<Texture2DArray> gpu_up_blocks_tex_;
	Ref<ImageTexture> gpu_up_lines_tex_;
	Ref<ImageTexture> gpu_up_geo_tex_;
	Vector4 gpu_up_last_params_ = Vector4(0.0f, 0.0f, 0.0f, 0.0f);
	bool gpu_up_has_params_ = false;
	AABB gpu_up_bounds_;
	int64_t gpu_up_reset_gen_sent_ = -1;
	int64_t gpu_up_cards_epoch_ = -1;
	bool gpu_up_mv_was_on_ = false;
	std::unordered_map<int64_t, KindSent> gpu_up_kinds_sent_;
	std::unordered_map<int64_t, bool> gpu_up_active_keys_;
	std::unordered_map<int64_t, GpuKindDelta> gpu_up_active_metas_;
	std::unordered_set<int64_t> gpu_up_pending_band_set_;
	std::deque<int64_t> gpu_up_pending_band_queue_;
	std::unordered_set<int64_t> gpu_up_kicked_band_keys_;
	double gpu_up_gh_lo_ = 0.0;
	double gpu_up_gh_hi_ = 0.0;

	void gpu_queue_pending_band_key(int64_t key);
	void gpu_erase_pending_band_key(int64_t key);
	void gpu_clear_pending_band_keys();

	// Band-readiness guard (--item-lod-band-ready-guard): prevents migrating items out of a ready
	// band into an undressed/hidden target band MultiMeshInstance3D until ItemCards finishes dressing it.
	std::atomic<bool> gpu_band_ready_guard_{true};
	mutable std::mutex gpu_ready_mx_;
	bool gpu_band_readiness_active_ = false;
	std::unordered_set<int64_t> gpu_ready_band_keys_;
	std::atomic<uint64_t> gpu_ready_gen_{ 1 };
	// Frame-thread snapshot of ready keys + keys deferred during this frame's sweep/spawn.
	bool gpu_frame_ready_active_ = false;
	uint64_t gpu_frame_ready_gen_ = 0;
	std::unordered_set<int64_t> gpu_frame_ready_keys_;
	std::unordered_set<int64_t> gpu_deferred_band_keys_tmp_;

	void gpu_snapshot_ready_keys();
	bool gpu_can_use_band_key(int64_t new_key, int64_t fallback_key, int cur_band);

	static int64_t item_of_key(int64_t key);
	bool ensure_kind_info(Object *cards_obj, std::unordered_map<int64_t, KindSent> &cache, int64_t base_id);
	bool gpu_frame_core(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band, GpuStagedFrame &out);

	void gpu_reset();
	void gpu_snapshot_table_stats_locked();
	void mark_gpu_rec_dirty(int32_t idx);
	void mark_gpu_blk_dirty(int32_t idx);
	void mark_gpu_kind_dirty(int32_t kind);
	bool gpu_blk_line_drawn(const DBlock &b) const;
	bool gpu_blk_wants_slot(const DBlock &b) const;
	bool gpu_rec_wants_slot(const ItemRec &r, int64_t t0) const;
	int32_t gpu_alloc_blk_slot();
	void gpu_release_blk_slot_raw(int32_t slot);
	void gpu_free_blk_slot(int32_t bi);
	void gpu_defer_free_blk_slot(int32_t bi);
	int32_t gpu_ensure_blk_slot(int32_t bi, int64_t t0);
	void gpu_write_blk_slot(int32_t slot, const float *tmp16);
	void gpu_pack_blk_raw(int32_t bi, int64_t t0, bool allow_future_smooth);
	bool gpu_pack_smooth_kf(float *out16, int32_t line, float old_place, float prev_clk_rel, float clk_rel,
			float t0_f, double p_at_t0, double v_new, double speed, double &hold_start, double &out_t_end);
	void gpu_free_rec_slots(int32_t idx);
	int gpu_alloc_slot(GpuKind &gk, int32_t rec_idx, int8_t copy_idx);
	void gpu_free_slot(GpuKind &gk, int local_slot);
	void gpu_set_slot_line(GpuKind &gk, int local_slot, int32_t new_line);
	void gpu_mv_mark_slot_dirty(GpuKind &gk, int s);
	Array gpu_truth_points_from_shadow_locked(const PackedFloat32Array &rects) const;
	bool gpu_want_compact(const GpuKind &gk) const;
	AABB gpu_compute_kind_bounds(const GpuKind &gk, const EvalSnap *snap, float height) const;
	void gpu_compact_kind(GpuKind &gk);
	int gpu_target_band(const ItemRec &r, int64_t t0, int cur_band) const;
	void gpu_sync_rec(int32_t idx, int64_t t0, const GpuSnapPos *snap, float prev_clk_rel, float clk_rel, float t0_f);
	void gpu_sync_blk(int32_t idx, int64_t t0, const GpuSnapPos *snap, float prev_clk_rel, float clk_rel, float t0_f);
	int gpu_sweep_bands(int64_t t0);
	void gpu_rebase(int64_t t0);
	void gpu_rebuild_geo_and_lines(bool need_geo, bool need_lines, Ref<Image> &out_geo, Ref<Image> &out_lines, bool &bounds_changed);
	GpuEvalOut gpu_eval_slot(int abs_slot, float clk_rel, bool check_drawn_mask) const;
	Array gpu_truth_points_locked(const PackedFloat32Array &rects) const;

	void reset_tables();
	int32_t rec_of(uint64_t uid, int32_t kind, int32_t stack);
	ItemRec *find_rec(uint64_t uid);
	void add_entry(ItemRec &r, int64_t u, int32_t blk, int32_t off, int32_t kind, int32_t stack, bool is_consolidate = false);
	void removal(uint64_t uid, int64_t u, int32_t from_line = -1);
	int32_t new_block(int32_t line, int64_t u, int32_t place);
	void retire(int32_t blk, int64_t u);
	void kf_update(int32_t blk, int64_t u, int32_t place);
	void end_tick(int64_t u);
	void truncate_after(int64_t r);
	void truncate_lines(int64_t r, const std::vector<uint8_t> &relay);
	bool slow_path(int32_t li, int64_t u, int32_t head, int32_t size, bool removals);
	bool cheap_path(const Snap &S, int64_t u);
	void consolidate(int64_t t0);
	void rebuild_geo();
	void point(int32_t line, double place, float &x, float &z, bool &hidden) const;
	static const Entry *entry_at(const ItemRec &r, int64_t t);
	float block_place(const DBlock &b, int64_t t) const;
	bool eval_item(const ItemRec &r, double drawn, Vector3 &pos, int32_t &line, double &place, bool &hidden) const;
	void hold_back(ItemRec &r, double drawn, int32_t line, double &place, Vector3 &pos, bool &hidden);

protected:
	static void _bind_methods();

public:
	BeltLinesDrawNative();
	int32_t place_at(const DBlock &b, int64_t t) const;
	void eval_chunk(int c, double drawn, int64_t t0, int32_t per);
	void eval_chunk_snap(int c, const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, double drawn, int64_t t0, int32_t per);
	void set_draw_snap(bool on);
	bool get_draw_snap() const { return draw_snap_.load(std::memory_order_acquire); }
	void set_gpu_snap(bool on);
	bool get_gpu_snap() const { return gpu_snap_.load(std::memory_order_acquire); }
	void set_gpu_smooth_exact(bool on);
	bool get_gpu_smooth_exact() const { return gpu_smooth_exact_.load(std::memory_order_acquire); }
	// frame()'s items on the engine's worker pool (on by default; off: on the calling thread, the same result).
	void set_threads(bool on);
	void set_chunk(int n);
	void set_frame_lean(bool on);
	void set_frame_index(bool on) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		index_on_ = on;
		index_ok_ = false;
		drawn_key_ok_ = false;
	}
	bool get_frame_lean() const { return frame_lean_; }
	void set_back_hold(bool on);
	void set_back_cap(double cap);
	double get_back_cap() const { return back_cap_; }
	void set_smooth_mode(const Variant &mode);
	String get_smooth_mode() const;
	int get_smooth_mode_id() const { return smooth_mode_; }
	void set_pipe_depth(int depth);
	int get_pipe_depth() const { return pipe_depth_; }
	bool get_pipe_depth_explicit() const { return pipe_depth_explicit_; }
	int get_staged_queued() const;
	double get_presented_tick() const {
		std::lock_guard<std::mutex> plk(gpu_presented_mx_);
		return gpu_presented_meta_.req_tick;
	}
	Vector3 get_presented_square() const {
		std::lock_guard<std::mutex> plk(gpu_presented_mx_);
		return gpu_presented_meta_.req_square;
	}
	bool is_attach_pending() const { return pend_attach_has_.load(std::memory_order_acquire); }
	bool get_last_force_full() const { return gpu_last_force_full_; }
	void set_resync_prune(bool on) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		resync_prune_ = on;
	}
	bool get_resync_prune() const { return resync_prune_; }
	void set_relabel_resync(bool on) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		relabel_resync_ = on;
	}
	bool get_relabel_resync() const { return relabel_resync_; }
	void set_patch_rehome(bool on) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		patch_rehome_ = on;
	}
	void set_rehome_partial(bool on) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		rehome_partial_ = on;
	}
	void set_gone_ghost(bool on) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		gone_ghost_ = on;
	}
	void set_turn_ghost(bool on) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		turn_ghost_ = on;
	}
	bool get_turn_ghost() const { return turn_ghost_; }
	void set_lines_seq_guard(bool on) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		lines_seq_guard_ = on;
		snap_drawn_key_ok_ = false;
	}
	bool get_lines_seq_guard() const { return lines_seq_guard_; }
	void set_gpu_audit_mode(const String &mode);
	String get_gpu_audit_mode() const;
	Dictionary gpu_audit_uploaded(double drawn_tick = -1.0);
	void set_draw_jump(double tiles) { draw_jump_.store(float(tiles < 0.0 ? 0.0 : tiles), std::memory_order_relaxed); }
	double get_draw_jump() const { return double(draw_jump_.load(std::memory_order_relaxed)); }
	void set_draw_jump_hold(bool on) { draw_jump_hold_.store(on, std::memory_order_relaxed); }
	bool get_draw_jump_hold() const { return draw_jump_hold_.load(std::memory_order_relaxed); }
	void set_blend_limit(bool on) { blend_limit_.store(on, std::memory_order_relaxed); }
	bool get_blend_limit() const { return blend_limit_.load(std::memory_order_relaxed); }
	void set_sweep_first(bool on) { sweep_first_ = on; }
	// (v2-worker-cost, --belt-v2-line-at-index=off) slow_path's line_at from a per-line index of the engine's undo
	// records built once a capture (Engine::build_undo_index); off: line_at walks every record from the engine's tick
	void set_line_at_index(bool on) { line_at_ix_on_ = on; }
	bool line_at_ix_on_ = true;
	mutable bool line_at_ix_live_ = false; // (capture_impl: built for this capture)
	mutable bool line_at_ix_armed_ = false;
	mutable lines_v2::Engine::UndoIndex line_at_ix_;
	bool line_at_(int32_t li, int64_t u, std::vector<lines_v2::Item> &items, std::vector<int32_t> &places,
			std::vector<lines_v2::Block> &blocks) const {
		if (!line_at_ix_live_ && line_at_ix_armed_ && eng_ != nullptr) {
			eng_->build_undo_index(line_at_ix_);
			line_at_ix_live_ = true;
		}
		return line_at_ix_live_ ? eng_->line_at_ix(line_at_ix_, li, u, items, places, blocks)
								: eng_->line_at(li, u, items, places, blocks);
	}
	void set_hist_keep(bool on) { hist_keep_ = on; }
	void set_dead_hold(bool on) { dead_hold_s_ = on; }
	void set_ease(bool on);
	bool get_ease() const { return ease_on_; }
	void set_ease_params(double max_ticks, double snap);
	// (M2 plan 2.8, D2) The engine gave item `a` the id `b` and `b` the id `a` (equal places and kinds: only the labels
	// differ): the two records change ids in by_uid_ and nothing is written (no item record, no keyframe). Returns false
	// when neither id is drawn here (a relabel of items not on a drawn line), true when something was swapped.
	// capture() calls it for the relabels a tick's undo record lists (lines_v2.h, track A); public for tests.
	bool relabel(int64_t a, int64_t b);
	bool relabel_locked(uint64_t a, uint64_t b, int64_t at = INT64_MIN);
	int32_t rec_line_locked(uint64_t uid) const;
	void apply_relabels(int64_t u);
	void undo_relabels_after(int64_t r, const std::vector<uint8_t> *relay);
	void set_back_params(double hold_ticks, double glide, double slack);
	// The ground rect in view (tiles, x0, z0, x1, z1; margin included by the caller): the items of lines with no piece
	// inside it are neither evaluated nor drawn. clear_view(): every line given to frame() drawn (before).
	void set_view(double x0, double z0, double x1, double z1);
	void clear_view();
	void set_draw_square(double sx, double sz, double r);
	void clear_draw_square();
	void set_seam_hold(bool on);
	bool get_seam_hold() const { return seam_hold_.load(std::memory_order_acquire); }
	void set_seam_hold_state(const Vector3 &outer_sq, const PackedInt32Array &ready_chunks);
	void clear_seam_hold_state();

	void attach(const Ref<BeltLinesNative> &engine);
	// (--belt-v2-async, BeltLinesNative::set_capture: on the engine's worker after each update it observes) capture()
	// for engine `who` only; every method here that reads or writes the tables waits for that worker first.
	int capture_from(const BeltLinesNative *who);
	// (round 13, BeltLinesNative::patch_async) the engine's worker holds the tables across a whole lane-changing update;
	// capture_held / refresh_geo_held: capture_from / sync_geo with the lock already held by the caller (no yields)
	std::mutex &tables_mutex() { return tables_mx_; }
	int capture_held(const BeltLinesNative *who);
	void refresh_geo_held() { refresh_geo(); }
	void set_async_skip(bool on) { async_skip_ = on; }
	void set_capture_skip(bool on) { capture_skip_ = on; }
	void set_defer_setters(bool on) { defer_setters_ = on; }
	void set_meta_relay(bool on) { meta_relay_ = on; }
	bool get_meta_relay() const { return meta_relay_; }
	bool get_defer_setters() const { return defer_setters_; }
	void set_stats_fast(bool on) { stats_fast_ = on; }
	bool get_stats_fast() const { return stats_fast_; }
	// (round 18) frame()'s changed list says, per kind, whether its buffer differs from the last one sent (a 4th element, 0/1)
	void set_skip_same(bool on);
	// The queued setters applied; the caller holds the tables' lock.
	void apply_pending_locked();
	// (--belt-v2-frame-skip, round 12) frame() never waits for the engine worker's capture: while it holds the tables
	// the frame's update is skipped (the last frame's buffers stay drawn) and truth_points gives its last answer.
	void set_frame_skip(bool on) { frame_skip_ = on; }
	void set_fast_capture(bool on) { fast_slow_ = on; }
	void set_capture_yield(bool on) { yield_on_ = on; }
	void set_yield_resync(bool on) { yield_resync_ = on; }
	void set_resync_touched(bool on) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		resync_touched_ = on;
	}
	// The engine tick the tables hold (INT64_MIN before the first capture).
	int64_t captured_tick() const { return cap_tick_.load(std::memory_order_acquire); }
	int64_t tables_from() const { return tables_from_.load(std::memory_order_acquire); }
	void clear();
	// Lane meta of pieces, as v1's drawing gets them (belt_lane_inset.gd shifted to the pack's lane offset):
	// [key, kind (BeltSim STRAIGHT 1, CURVE 2, UG_VISIBLE 3, UG_HIDDEN 4), length, step, x0, y0, xm, ym, x1, y1] a
	// piece, 1/256 tile, (x0, y0) its front end. Merged into what was given before.
	void set_pieces(const PackedInt64Array &meta);
	// (M2 step 6) metas of the pieces told to Engine::patch (the geometry of those pieces only is made again); sync_geo
	// brings the geometry up to the engine's table at once (BeltLinesNative::patch calls it, so a frame between a patch
	// and the next capture never reads indices of the old table)
	void update_pieces(const PackedInt64Array &meta);
	void sync_geo();
	void set_height(double h);
	void set_curve_blend(double b);
	// An item kind's look as ItemCards has it: model variants (variant_count), lift() y, pile_step().
	void set_kind(int kind, int variants, double lift, double pile);
	void set_kind_full(int kind, int variants, double lift, double pile, bool turns);
	void set_gpu_mode(bool on);
	void set_gpu_vars_all(bool on);
	bool get_gpu_vars_all() const { return gpu_vars_all_.load(std::memory_order_acquire); }
	void set_gpu_tight_bounds(bool on);
	bool get_gpu_tight_bounds() const { return gpu_tight_bounds_.load(std::memory_order_acquire); }
	void set_gpu_compact_tight(bool on) {
		gpu_compact_tight_.store(on, std::memory_order_release);
		gpu_sync_fastpath_meta();
	}
	bool get_gpu_compact_tight() const { return gpu_compact_tight_.load(std::memory_order_acquire); }
	void set_lod_bands(bool split, const Vector3 &anchor, double d1, double d2, const Vector2 &jit);
	// (--item-lod-band-hyst) library-wide beltn::band_hyst: 4.0 default, 1.5 = old.
	void set_band_hyst(double h);
	double get_band_hyst() const { return beltn::band_hyst; }
	// (--item-lod-band-ready-guard) keep items in their current ready band until target band is dressed.
	void set_band_ready_guard(bool on) { gpu_band_ready_guard_.store(on, std::memory_order_release); }
	bool get_band_ready_guard() const { return gpu_band_ready_guard_.load(std::memory_order_acquire); }
	void set_band_readiness_active(bool on);
	void set_band_key_ready(int64_t key, bool ready);
	void clear_band_ready_keys();
	Dictionary gpu_frame(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band);
	bool gpu_stage_frame(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band);
	bool gpu_stage_frame_meta(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band, const Vector3 &req_square);
	bool gpu_worker_submit(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band, const Vector3 &req_square);
	bool gpu_worker_ready() const;
	void gpu_worker_wait();
	void gpu_worker_stop();
	void set_gpu_shadow_on(bool on);
	bool get_gpu_shadow_on() const { return gpu_shadow_on_.load(std::memory_order_acquire); }
	void set_gpu_job_cfg(bool on) { gpu_job_cfg_.store(on, std::memory_order_release); }
	bool get_gpu_job_cfg() const { return gpu_job_cfg_.load(std::memory_order_acquire); }
	void set_gpu_presented_truth(bool on);
	bool get_gpu_presented_truth() const { return gpu_presented_truth_.load(std::memory_order_acquire); }
	void set_gpu_mv_fast(bool on) { gpu_mv_fast_.store(on, std::memory_order_release); }
	bool get_gpu_mv_fast() const { return gpu_mv_fast_.load(std::memory_order_acquire); }
	void set_gpu_mv_uid(bool on) { gpu_mv_uid_.store(on, std::memory_order_release); }
	bool get_gpu_mv_uid() const { return gpu_mv_uid_.load(std::memory_order_acquire); }
	void set_snap_delta(bool on) { snap_delta_on_.store(on, std::memory_order_release); }
	bool get_snap_delta() const { return snap_delta_on_.load(std::memory_order_acquire); }
	void set_gpu_worker_wtp(bool on) { gpu_worker_wtp_.store(on, std::memory_order_release); }
	bool get_gpu_worker_wtp() const { return gpu_worker_wtp_.load(std::memory_order_acquire); }
	Dictionary gpu_apply_staged(Object *cards_obj, bool want_mv, int mv_band, double gh_lo, double gh_hi);
	void gpu_clear_staged();
	void gpu_upload_reset(Object *cards_obj, bool clear_shader_params);
	// (--belt-v2-gpu-layer-cap) the device's most texture array layers (RenderingDevice LIMIT_MAX_TEXTURE_ARRAY_LAYERS),
	// 0 = none: the items' and blocks' tables keep their pages within it (taller pages past it)
	void set_gpu_max_layers(int64_t n);
	int gpu_max_layers_ = 0;
	bool sync_kind_info(int64_t base_id, Object *cards_obj);
	Array post_frame_cpu(const Array &changed, Object *cards_obj, bool aabb_hold, bool skip_same, int upload_every, int post_budget_us);
	void clear_cpu_post(Object *cards_obj);
	void reset_cpu_post(bool rebuild_kinds);
	PackedFloat32Array gpu_mv_buf(int64_t key) const;
	PackedFloat32Array gpu_mv_prev_buf(int64_t key) const;
	PackedFloat64Array gpu_eval_items_at(double drawn, const PackedInt64Array &lines) const;
	PackedInt64Array gpu_slot_uids() const;
	// Brings the tables to the engine's tick. Returns the ticks read.
	int capture();
	// Non-blocking check whether a capture is needed (false while worker is busy or nothing changed).
	bool needs_capture();
	// Places the items of `lines` at `drawn` (a float tick) into the per-kind buffers. Returns [[key, n, cap], ...]
	// for the kinds whose count changed or that hold items (their buffers rewritten).
	Array frame(const PackedInt64Array &lines, double drawn);
	// (--belt-v2-playback) the file loaded (false: not one); the newest game tick the client has been given, each frame
	bool load_playback(const String &path);
	void set_playback_reached(int64_t tick);
	Dictionary playback_stats() const;
	// (--belt-playback=live) the readings to draw beside v2's items: a BeltPlaybackLive, null for none. Before the first
	// frame. The trace (tests): uid, kind, x, z, who drew it (1 playback, 2 v2, 3 v2 for being near the edge), lane key and place (-1: under the
	// ground) of every item of the last frame.
	void set_playback_live(const Ref<RefCounted> &source);
	void set_live_trace(bool on);
	PackedFloat64Array live_trace(const PackedFloat64Array &rect) const;
	PackedInt64Array live_covered() const; // the lanes playback answered for in the last frame
	PackedFloat32Array buf(int64_t key) const;
	AABB bounds(int64_t key) const;
	PackedInt64Array keys() const;
	// (tests) [uid, line, line place (-1 between lines), x, y, z, shown (0: under the ground)] an item on `lines`
	// (empty: all) at `drawn`, from the same evaluation frame() writes.
	PackedFloat64Array items_at(double drawn, const PackedInt64Array &lines) const;
	// World position (Vector3) of item `uid` at `drawn`, or null if absent / underground (hidden).
	Variant item_position(int64_t uid, double drawn) const;
	String debug_uid(int64_t uid, double drawn) const;
	String debug_nogeo() const;
	bool debug_dead_entry(int64_t uid, int64_t tick_dead, int64_t tick_live);
	bool debug_push_entry(int64_t uid, int64_t tick, int32_t off_delta);
	// (belt_truth_log.gd) [[key, PackedInt32Array x, z in 1/256 tile], ...]: the last frame's instances (not a
	// pile's copy) inside any of the rectangles [x0, z0, x1, z1, ...] (empty: everything).
	Array truth_points(const PackedFloat32Array &rects) const;
	// The GPU twin's tables (belt_lines_v2.gdshaderinc) for clock `drawn`: "items" (per key: 8 floats an instance),
	// "blocks", "lines", "pieces", "points", "base" (the tick every table's ticks count from).
	Dictionary gpu_tables(double drawn) const;
	// [records written, keyframes written, blocks made, slow paths, quick paths, resyncs, rewinds seen, lost
	// history, capture us, evaluation us, items drawn, live items, live blocks, ticks read]
	Dictionary stats() const;
	// (tests, round 13) another thread holds the tables' lock for `ms` (as the engine worker's capture does); returns once
	// it holds it. debug_hold_wait() joins it.
	void debug_hold_tables(int ms);
	void debug_hold_wait();
	// (use-after-free guard) the engine that captures into this drawing (set_capture) is remembered by ObjectID; the
	// destructor tells it to let its worker finish and forget this drawing before the tables go.
	void note_capture_owner(uint64_t id) { cap_owner_ = id; }
	~BeltLinesDrawNative();
	uint64_t cap_owner_ = 0;
	void reset_stats();
	int64_t tick() const { return cap_tick_.load(std::memory_order_acquire); }
	// (tests) A block's keyframes [t, p, v, ...] for the block holding item uid's latest entry.
	PackedInt64Array block_of(int64_t uid) const;
	Array item_debug(int64_t uid) const;
};

} // namespace godot
